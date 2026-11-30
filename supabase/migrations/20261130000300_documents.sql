-- Lot 7.6 : documents PDF (décisions A1, D1, E1, F1 du 30/11/2026, ADR-059).
--   * PDF seulement, lus DANS Privio (lecteur intégré à Android) : jamais ouverts par une
--     autre application ; 10 Mio au plus (document_max_bytes) ; 5 par compte et par jour
--     (document_daily_limit), groupes inclus, décomptés à la réservation et remboursés si le
--     fichier est refusé ou l'envoi abandonné ;
--   * envoi en morceaux d'1 Mio par la fonction « document-send » (même compartiment privé
--     de morceaux que les vidéos, « video-parts ») ; le serveur vérifie le fichier (PDF
--     complet, non protégé par mot de passe, taille réelle) avant le dépôt dans le
--     compartiment privé « documents » ;
--   * le message porte le nom du document (1 à 120 caractères) ; lecture réservée aux
--     membres, effacement avec le message ; exceptions par compte et par groupe.

-- ---------------------------------------------------------------------------
-- 1. Réglages : « Documents » devient un interrupteur ordinaire, activé (décision F1)
-- ---------------------------------------------------------------------------
update private.policy_definitions
   set implemented = true, default_value = 'true', category = 'features', label_fr = 'Documents',
       admin_locked = false, sort_order = 56, unit = 'bool', advanced = false,
       description_fr = 'Envoi de documents PDF.',
       effect_fr = 'Désactivés : plus d’envoi de documents ; ceux déjà envoyés restent lisibles.'
 where key = 'document_upload_enabled';

insert into private.policy_definitions
  (key, value_type, default_value, min_value, max_value, allowed_values, client_visible, implemented,
   description_fr, category, label_fr, unit, admin_locked, advanced, sort_order, effect_fr)
values
  ('document_daily_limit', 'integer', '5', 0, 20, null, true, true,
   'Documents par compte et par jour, groupes inclus.', 'media', 'Documents par compte et par jour',
   'nb', false, false, 17,
   'Compté sur la journée en cours (heure de Ouagadougou), groupes compris. 0 = envoi de documents impossible.'),
  ('document_max_bytes', 'integer', '10485760', 1048576, 20971520, null, true, true,
   'Taille maximale d’un document PDF (octets).', 'media', 'Taille maximale d’un document', 'o',
   false, false, 28, 'S’applique aux prochains documents.');

-- ---------------------------------------------------------------------------
-- 2. Quota journalier de documents
-- ---------------------------------------------------------------------------
create table private.document_quota_daily (
  user_id    uuid    not null references auth.users (id) on delete cascade,
  quota_day  date    not null,
  used       integer not null default 0 check (used >= 0),
  updated_at timestamptz not null default now(),
  primary key (user_id, quota_day)
);
revoke all on private.document_quota_daily from public, anon, authenticated;

create or replace function public.get_document_quota()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_uid   uuid := private.require_active_user();
  v_day   date := private.quota_day();
  v_limit integer := (private.user_policy(v_uid, 'document_daily_limit') #>> '{}')::integer;
  v_used  integer := coalesce((select q.used from private.document_quota_daily q
                                where q.user_id = v_uid and q.quota_day = v_day), 0);
  v_tz    text := private.policy_value('quota_timezone') #>> '{}';
begin
  return jsonb_build_object(
    'limit', v_limit,
    'used', v_used,
    'remaining', greatest(v_limit - v_used, 0),
    'day', v_day,
    'resets_at', ((v_day + 1)::timestamp at time zone v_tz));
end;
$$;

-- ---------------------------------------------------------------------------
-- 3. Messages et registre des médias : type « document »
-- ---------------------------------------------------------------------------
alter table public.messages drop constraint if exists messages_kind_check;
alter table public.messages add constraint messages_kind_check
  check (kind in ('text', 'system', 'voice', 'photo', 'video', 'document', 'sticker', 'gif', 'poll'));

alter table public.messages drop constraint if exists messages_content_check;
alter table public.messages add constraint messages_content_check check (
  case
    when deleted_at is not null then
      body is null and media_path is null and media_duration_ms is null and media_width is null
      and media_height is null and media_waveform is null
    when kind = 'voice' then
      body is null and (media_path is not null or view_once) and media_duration_ms is not null
      and media_width is null and media_height is null
    when kind = 'photo' then
      (media_path is not null or view_once) and media_width is not null and media_height is not null
      and media_duration_ms is null and media_waveform is null
    when kind = 'video' then
      media_path is not null and media_width is not null and media_height is not null
      and media_duration_ms is not null and media_waveform is null and not view_once
    -- Lot 7.6 : document, désigné par son nom.
    when kind = 'document' then
      body is not null and media_path is not null and media_width is null and media_height is null
      and media_duration_ms is null and media_waveform is null and not view_once
    when kind = 'gif' then
      body is null and media_path is not null and media_width is not null and media_height is not null
      and media_duration_ms is null and media_waveform is null
    when kind = 'sticker' then
      body is not null and media_duration_ms is null and media_waveform is null
      and ((media_path is null and media_width is null and media_height is null)
           or (media_path is not null and media_width is not null and media_height is not null))
    else
      body is not null and media_path is null and media_duration_ms is null and media_width is null
      and media_height is null and media_waveform is null
  end
);

alter table private.media_objects drop constraint if exists media_objects_bucket_check;
alter table private.media_objects add constraint media_objects_bucket_check
  check (bucket in ('voice', 'photos', 'avatars', 'gifs', 'previews', 'stickers', 'videos', 'documents'));

-- ---------------------------------------------------------------------------
-- 4. Envoi d'un document (fonction « document-send »)
-- ---------------------------------------------------------------------------
-- Étape 1 (application) : réserver ET débiter le quota, d'un seul tenant ; taille annoncée
-- contrôlée d'abord. Idempotent : même identifiant client → même réservation.
create or replace function public.prepare_document_message(
  p_conversation_id uuid, p_client_msg_id uuid, p_bytes integer
)
returns table (path text, state text, message_id uuid, remaining integer)
language plpgsql
volatile
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_uid   uuid := private.require_member(p_conversation_id);
  v_msg   public.messages%rowtype;
  v_row   private.media_objects%rowtype;
  v_path  text;
  v_day   date := private.quota_day();
  v_limit integer := (private.user_policy(auth.uid(), 'document_daily_limit') #>> '{}')::integer;
  v_used  integer;
begin
  if p_client_msg_id is null then
    raise exception 'BODY_INVALID' using errcode = 'P0001';
  end if;
  select * into v_msg from public.messages m
   where m.sender_id = v_uid and m.client_msg_id = p_client_msg_id;
  if found then
    if v_msg.conversation_id <> p_conversation_id then
      raise exception 'IDEMPOTENCY_CONFLICT' using errcode = 'P0001';
    end if;
    return query select null::text, 'sent'::text, v_msg.id, null::integer;
    return;
  end if;

  if not (private.group_policy(p_conversation_id, 'document_upload_enabled') #>> '{}')::boolean then
    raise exception 'FEATURE_DISABLED' using errcode = 'P0001', detail = 'document_upload_enabled';
  end if;
  perform private.check_can_post(p_conversation_id, v_uid);
  if p_bytes is null or p_bytes < 1 then
    raise exception 'BODY_INVALID' using errcode = 'P0001';
  end if;
  if p_bytes > private.policy_int('document_max_bytes') then
    raise exception 'MEDIA_TOO_LARGE' using errcode = 'P0001';
  end if;

  insert into private.media_objects (path, bucket, owner_id, conversation_id, client_msg_id, quota_day)
  values (p_conversation_id::text || '/' || gen_random_uuid()::text || '.pdf', 'documents',
          v_uid, p_conversation_id, p_client_msg_id, v_day)
  on conflict (owner_id, client_msg_id) do nothing
  returning private.media_objects.path into v_path;

  if v_path is not null then
    insert into private.document_quota_daily as q (user_id, quota_day, used)
    values (v_uid, v_day, 1)
    on conflict (user_id, quota_day) do update
      set used = q.used + 1, updated_at = now()
      where q.used < v_limit
    returning q.used into v_used;
    if v_used is null or v_used > v_limit then
      raise exception 'DOCUMENT_QUOTA_REACHED' using errcode = 'P0001';
    end if;
  end if;

  select * into v_row from private.media_objects o
   where o.owner_id = v_uid and o.client_msg_id = p_client_msg_id;
  if v_row.conversation_id is distinct from p_conversation_id or v_row.bucket <> 'documents' then
    raise exception 'IDEMPOTENCY_CONFLICT' using errcode = 'P0001';
  end if;
  return query
    select v_row.path, v_row.state, null::uuid,
           greatest(v_limit - coalesce((select q.used from private.document_quota_daily q
                                         where q.user_id = v_uid and q.quota_day = v_day), 0), 0);
end;
$$;

-- Morceau suivant (application) : la réservation doit être à moi et encore ouverte.
create or replace function public.document_upload_target(p_client_msg_id uuid)
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_uid  uuid := private.require_active_user();
  v_path text;
begin
  select o.path into v_path from private.media_objects o
   where o.owner_id = v_uid and o.client_msg_id = p_client_msg_id and o.bucket = 'documents'
     and o.state = 'reserved';
  if v_path is null then
    raise exception 'MEDIA_NOT_FOUND' using errcode = 'P0001';
  end if;
  return v_path;
end;
$$;

-- Limite appliquée par document-send (SERVICE).
create or replace function public.document_limits()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  perform private.require_service();
  return jsonb_build_object('max_bytes', private.policy_int('document_max_bytes'));
end;
$$;

-- Étape 2 (SERVICE, après vérification du fichier par document-send).
create or replace function public.commit_document_upload(p_path text, p_bytes integer)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
begin
  perform private.require_service();
  if p_bytes is null or p_bytes < 1 or p_bytes > private.policy_int('document_max_bytes') then
    raise exception 'MEDIA_TOO_LARGE' using errcode = 'P0001';
  end if;
  update private.media_objects
     set state = 'uploaded', bytes = p_bytes
   where path = p_path and bucket = 'documents' and state in ('reserved', 'uploaded');
  if not found then
    raise exception 'MEDIA_NOT_FOUND' using errcode = 'P0001';
  end if;
end;
$$;

-- Étape 3 (application, via document-send) : publier, avec le nom du document.
create or replace function public.send_document_message(
  p_conversation_id uuid,
  p_client_msg_id   uuid,
  p_name            text default null,
  p_reply_to_id     uuid default null,
  p_ttl_seconds     integer default null
)
returns table (id uuid, sent_at timestamptz, expires_at timestamptz, body text,
               media_path text, media_bytes integer)
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_uid uuid := private.require_member(p_conversation_id);
  v_obj private.media_objects%rowtype;
  v     public.messages%rowtype;
begin
  select * into v from public.messages m
   where m.sender_id = v_uid and m.client_msg_id = p_client_msg_id;
  if not found then
    select * into v_obj from private.media_objects o
     where o.owner_id = v_uid and o.client_msg_id = p_client_msg_id and o.bucket = 'documents';
    if not found or v_obj.state not in ('uploaded', 'attached') then
      raise exception 'MEDIA_NOT_FOUND' using errcode = 'P0001';
    end if;
    if v_obj.conversation_id <> p_conversation_id then
      raise exception 'IDEMPOTENCY_CONFLICT' using errcode = 'P0001';
    end if;
    v := private.post_message(v_uid, p_conversation_id, p_client_msg_id, 'document', p_name,
                              p_reply_to_id, p_ttl_seconds, v_obj.path, null, null, null);
    update private.media_objects o set state = 'attached', message_id = v.id
     where o.path = v_obj.path and o.state = 'uploaded';
  elsif v.conversation_id <> p_conversation_id then
    raise exception 'IDEMPOTENCY_CONFLICT' using errcode = 'P0001';
  end if;
  return query
    select v.id, v.sent_at, v.expires_at, v.body, v.media_path,
           (select o.bytes from private.media_objects o where o.path = v.media_path);
end;
$$;

-- ---------------------------------------------------------------------------
-- 5. Lecture : comme une photo ; console : document signalé
-- ---------------------------------------------------------------------------
create or replace function private.can_read_document(p_name text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select private.session_is_active() and exists (
    select 1 from public.messages m
     where m.media_path = p_name and m.kind = 'document'
       and m.deleted_at is null and m.expires_at > now()
       and private.can_see_message(m.conversation_id, m.sent_at, auth.uid())
       and not private.erased_for(m.id, auth.uid())
  );
$$;

do $$
begin
  if to_regclass('storage.buckets') is not null then
    insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
    values ('documents', 'documents', false, 20971520, array['application/pdf'])
    on conflict (id) do update
      set public = false,
          file_size_limit = excluded.file_size_limit,
          allowed_mime_types = excluded.allowed_mime_types;
    execute 'drop policy if exists privio_document_read on storage.objects';
    execute $p$
      create policy privio_document_read on storage.objects
        for select to authenticated
        using (bucket_id = 'documents' and private.can_read_document(name))
    $p$;
    execute 'drop policy if exists privio_document_evidence_read on storage.objects';
    execute $p$
      create policy privio_document_evidence_read on storage.objects
        for select to authenticated
        using (bucket_id = 'documents' and private.can_read_evidence(name))
    $p$;
  else
    raise notice 'Storage absent : compartiment « documents » non créé (test local)';
  end if;
end;
$$;

-- ---------------------------------------------------------------------------
-- 6. Fonctions existantes : le type « document » (reprises de leur dernière version)
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.console_set_override(p_scope text, p_id uuid, p_key text, p_value jsonb, p_days integer, p_note text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_uid    uuid := private.require_console('{owner}');
  v_target text;
begin
  if not ((p_scope = 'user' and p_key in ('photo_daily_limit', 'video_daily_limit', 'document_daily_limit', 'group_create_enabled', 'calls_video_enabled'))
          or (p_scope = 'group' and p_key in ('group_max_members', 'photo_enabled', 'video_upload_enabled', 'document_upload_enabled', 'link_preview_enabled')))
     or (p_days is not null and p_days not between 1 and 365)
     or char_length(coalesce(p_note, '')) > 500 then
    raise exception 'BODY_INVALID' using errcode = 'P0001';
  end if;
  if p_scope = 'user' then
    select '@' || pr.handle into v_target from public.profiles pr where pr.id = p_id and pr.deleted_at is null;
  else
    select c.title into v_target from public.conversations c where c.id = p_id and c.kind = 'group';
  end if;
  if v_target is null then
    raise exception 'USER_NOT_FOUND' using errcode = 'P0001';
  end if;
  if p_value is null then
    update private.policies set enabled = false, updated_by = v_uid
     where key = p_key and scope_type = p_scope and scope_id = p_id and enabled;
  else
    insert into private.policies (key, scope_type, scope_id, value, enabled, updated_by, expires_at, note)
    values (p_key, p_scope, p_id, p_value, true, v_uid,
            case when p_days is null then null else now() + make_interval(days => p_days) end,
            nullif(btrim(coalesce(p_note, '')), ''))
    on conflict (key, scope_type, scope_id) do update
      set value = excluded.value, enabled = true, updated_by = excluded.updated_by,
          expires_at = excluded.expires_at, note = excluded.note;
  end if;
  perform private.admin_log(v_uid, 'override', jsonb_build_object(
    'scope', p_scope, 'target', v_target, 'key', p_key, 'value', p_value, 'days', p_days));
  if p_scope = 'user' then
    -- Son application relit ses réglages.
    perform private.signal_user(p_id, null, 'moderation');
  end if;
end;
$function$;

CREATE OR REPLACE FUNCTION private.feature_guard_messages()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
begin
  case new.kind
    when 'voice' then perform private.require_feature('voice_enabled');
    when 'photo' then
      if not (private.group_policy(new.conversation_id, 'photo_enabled') #>> '{}')::boolean then
        raise exception 'FEATURE_DISABLED' using errcode = 'P0001', detail = 'photo_enabled';
      end if;
    when 'gif' then perform private.require_feature('gif_enabled');
    -- Lot 7.6 : documents (réglage « Documents », exception possible par groupe).
    when 'document' then
      if not (private.group_policy(new.conversation_id, 'document_upload_enabled') #>> '{}')::boolean then
        raise exception 'FEATURE_DISABLED' using errcode = 'P0001', detail = 'document_upload_enabled';
      end if;
    -- Lot 7.5 : vidéos (réglage « Vidéos » de la console).
    when 'video' then
      if not (private.group_policy(new.conversation_id, 'video_upload_enabled') #>> '{}')::boolean then
        raise exception 'FEATURE_DISABLED' using errcode = 'P0001', detail = 'video_upload_enabled';
      end if;
    else null;
  end case;
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION private.messages_media_guard()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  if old.kind in ('voice', 'photo', 'video', 'document') and new.deleted_at is null
     and new.body is distinct from old.body then
    raise exception 'MESSAGE_NOT_EDITABLE' using errcode = 'P0001';
  end if;
  if old.kind = 'voice' and new.deleted_at is null and old.media_waveform is not null
     and new.media_waveform is distinct from old.media_waveform then
    raise exception 'MESSAGE_NOT_EDITABLE' using errcode = 'P0001';
  end if;
  if new.deleted_at is not null and old.media_path is not null then
    perform private.mark_media_for_purge(old.media_path);
    new.media_path := null;
    new.media_duration_ms := null;
    new.media_width := null;
    new.media_height := null;
    new.media_waveform := null;
  end if;
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION private.post_message(p_uid uuid, p_conversation_id uuid, p_client_msg_id uuid, p_kind text, p_body text, p_reply_to_id uuid, p_ttl_seconds integer, p_media_path text DEFAULT NULL::text, p_duration_ms integer DEFAULT NULL::integer, p_width integer DEFAULT NULL::integer, p_height integer DEFAULT NULL::integer)
 RETURNS messages
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_body     text := case p_kind
                       when 'text'  then btrim(coalesce(p_body, ''))
                       when 'photo' then nullif(btrim(coalesce(p_body, '')), '')
                       when 'video' then nullif(btrim(coalesce(p_body, '')), '')
                       when 'document' then btrim(coalesce(p_body, ''))
                       when 'sticker' then btrim(coalesce(p_body, ''))
                     end;
  v_existing public.messages%rowtype;
  v_reply    public.messages%rowtype;
  v_row      public.messages%rowtype;
  v_ttl      integer;
begin
  if p_client_msg_id is null then
    raise exception 'BODY_INVALID' using errcode = 'P0001';
  end if;

  -- Idempotence : un renvoi (réseau instable) renvoie le message déjà créé.
  select * into v_existing from public.messages m
   where m.sender_id = p_uid and m.client_msg_id = p_client_msg_id;
  if found then
    if v_existing.conversation_id <> p_conversation_id then
      raise exception 'IDEMPOTENCY_CONFLICT' using errcode = 'P0001';
    end if;
    return v_existing;
  end if;

  perform private.check_can_post(p_conversation_id, p_uid);
  if p_kind = 'text'
     and (char_length(v_body) = 0 or char_length(v_body) > private.policy_int('message_max_chars')) then
    raise exception 'BODY_INVALID' using errcode = 'P0001';
  end if;
  if p_kind in ('photo', 'video') and v_body is not null
     and char_length(v_body) > private.policy_int('photo_caption_max_chars') then
    raise exception 'BODY_INVALID' using errcode = 'P0001';
  end if;
  -- Lot 7.6 : un document porte son nom (1 à 120 caractères, sans caractère de contrôle).
  if p_kind = 'document'
     and (char_length(v_body) = 0 or char_length(v_body) > 120 or v_body ~ '[[:cntrl:]]') then
    raise exception 'BODY_INVALID' using errcode = 'P0001';
  end if;
  -- Lot 7.3a : un autocollant est désigné par « série/nom » (jamais d'image envoyée).
  if p_kind = 'sticker' and v_body !~ '^[a-z0-9_]{1,40}/[a-z0-9_]{1,40}$' then
    raise exception 'BODY_INVALID' using errcode = 'P0001';
  end if;
  if p_reply_to_id is not null then
    select * into v_reply from public.messages m where m.id = p_reply_to_id;
    if not found or v_reply.conversation_id <> p_conversation_id or v_reply.expires_at <= now()
       or v_reply.kind not in ('text', 'voice', 'photo', 'video', 'document', 'sticker', 'gif')
       or not private.can_see_message(p_conversation_id, v_reply.sent_at, p_uid) then
      raise exception 'REPLY_NOT_FOUND' using errcode = 'P0001';
    end if;
  end if;

  perform private.consume_rate_limit(p_uid, 'message_send',
    private.policy_int('message_send_hourly_limit'), interval '1 hour');

  -- Durée : celle choisie pour ce message, jamais au-delà de celle de la discussion.
  v_ttl := private.effective_ttl(p_conversation_id);
  if p_ttl_seconds is not null then
    if p_ttl_seconds < private.policy_int('message_ttl_min_minutes') * 60 then
      raise exception 'TTL_INVALID' using errcode = 'P0001';
    end if;
    v_ttl := least(p_ttl_seconds, v_ttl);
  end if;

  begin
    insert into public.messages
      (conversation_id, sender_id, client_msg_id, kind, body, reply_to_id, sent_at, expires_at,
       media_path, media_duration_ms, media_width, media_height)
    values
      (p_conversation_id, p_uid, p_client_msg_id, p_kind, v_body, p_reply_to_id, now(),
       now() + make_interval(secs => v_ttl), p_media_path, p_duration_ms, p_width, p_height)
    returning * into v_row;
  exception when unique_violation then
    -- Même message envoyé deux fois au même instant : on renvoie le premier.
    select * into v_existing from public.messages m
     where m.sender_id = p_uid and m.client_msg_id = p_client_msg_id;
    return v_existing;
  end;

  update public.conversations set last_message_at = v_row.sent_at where id = p_conversation_id;
  -- L'expéditeur a forcément reçu et lu son propre message.
  update public.conversation_members
     set delivered_up_to = greatest(coalesce(delivered_up_to, v_row.sent_at), v_row.sent_at),
         read_up_to      = greatest(coalesce(read_up_to, v_row.sent_at), v_row.sent_at),
         archived_at     = null
   where conversation_id = p_conversation_id and user_id = p_uid;
  -- Un nouveau message désarchive la discussion chez les autres membres.
  update public.conversation_members set archived_at = null
   where conversation_id = p_conversation_id and user_id <> p_uid;

  perform private.signal_members(p_conversation_id, 'message');
  return v_row;
end;
$function$;

CREATE OR REPLACE FUNCTION public.list_conversations()
 RETURNS TABLE(conversation_id uuid, kind text, peer_id uuid, peer_handle text, peer_display_name text, peer_avatar_path text, peer_deleted boolean, blocked boolean, last_message_id uuid, last_sender_id uuid, last_sender_name text, last_body text, last_deleted boolean, last_sent_at timestamp with time zone, last_expires_at timestamp with time zone, last_kind text, ttl_seconds integer, unread_count integer, pinned boolean, archived boolean, muted_until timestamp with time zone, peer_delivered_up_to timestamp with time zone, peer_read_up_to timestamp with time zone, sort_at timestamp with time zone, title text, description text, avatar_path text, member_count integer, my_role text, posting text, info_editing text, cleared_before timestamp with time zone, clear_request_by uuid, clear_request_expires_at timestamp with time zone, clear_request_delete boolean, read_erase_seconds integer, secret boolean, announcement boolean)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
#variable_conflict use_column
declare
  v_uid uuid := private.require_active_user();
  v_max integer := private.policy_int('message_ttl_hours') * 3600;
begin
  return query
  with mine as (
    select c.id, c.kind, c.created_by, c.created_at, c.ttl_seconds, c.title, c.description,
           c.avatar_path, c.posting, c.info_editing, c.cleared_at, c.read_erase_seconds, c.announcement,
           me.joined_at, me.read_up_to, me.pinned_at, me.archived_at, me.muted_until, me.role,
           me.cleared_before, me.hidden_at, me.secret_at,
           private.member_since(c.id, v_uid) as since
      from public.conversation_members me
      join public.conversations c on c.id = me.conversation_id
     where me.user_id = v_uid and me.left_at is null
  ),
  visible as (
    select m.*, er.erase_at from public.messages m
      join mine on mine.id = m.conversation_id
      left join private.read_erasures er on er.message_id = m.id and er.user_id = v_uid
     where m.expires_at > now() and m.sent_at >= mine.since
       and (er.erase_at is null or er.erase_at > now())
       and not exists (select 1 from public.message_hidden h where h.message_id = m.id and h.user_id = v_uid)
       and not (m.kind = 'system' and private.hidden_member_event(m.conversation_id, m.sender_id, m.body, v_uid))
  ),
  last_msg as (
    select distinct on (v.conversation_id) v.* from visible v
     order by v.conversation_id, v.sent_at desc
  ),
  unread as (
    select v.conversation_id, count(*)::int as n from visible v
      join mine on mine.id = v.conversation_id
     where v.sender_id is distinct from v_uid and v.deleted_at is null
       and v.kind in ('text', 'voice', 'photo', 'video', 'document', 'sticker', 'gif', 'poll')
       and (mine.read_up_to is null or v.sent_at > mine.read_up_to)
     group by v.conversation_id
  ),
  others as (
    -- Accusés agrégés d'un groupe : « lu » ne tient compte que des membres qui partagent
    -- leurs accusés de lecture.
    select o.conversation_id,
           count(*)::int as n,
           case when bool_or(o.delivered_up_to is null) then null else min(o.delivered_up_to) end as delivered,
           case when count(*) filter (where private.read_receipts_on(o.conversation_id, o.user_id)) = 0 then null
                when bool_or(o.read_up_to is null)
                       filter (where private.read_receipts_on(o.conversation_id, o.user_id)) then null
                else min(o.read_up_to) filter (where private.read_receipts_on(o.conversation_id, o.user_id)) end as read
      from public.conversation_members o
      join mine on mine.id = o.conversation_id
     where o.user_id <> v_uid and o.left_at is null
     group by o.conversation_id
  ),
  direct_peer as (
    select peer.conversation_id, peer.user_id, peer.delivered_up_to,
           case when private.read_receipts_on(peer.conversation_id, peer.user_id) then peer.read_up_to end as read_up_to
      from public.conversation_members peer
      join mine on mine.id = peer.conversation_id and mine.kind = 'direct'
     where peer.user_id <> v_uid
  )
  select mine.id, mine.kind,
         dp.user_id, p.handle, p.display_name,
         case when mine.kind = 'direct' and p.deleted_at is null
              then private.avatar_for(dp.user_id, v_uid, p.avatar_path) end,
         mine.kind = 'direct' and (p.id is null or p.deleted_at is not null),
         mine.kind = 'direct' and coalesce(private.is_blocked_between(v_uid, dp.user_id), false),
         lm.id, lm.sender_id,
         case when lm.sender_id = v_uid then null
              else (select sp.display_name from public.profiles sp where sp.id = lm.sender_id) end,
         lm.body, lm.deleted_at is not null, lm.sent_at, least(lm.expires_at, lm.erase_at), lm.kind,
         least(coalesce(mine.ttl_seconds, v_max), v_max),
         coalesce(u.n, 0),
         mine.pinned_at is not null, mine.archived_at is not null,
         case when mine.muted_until > now() then mine.muted_until end,
         case when mine.kind = 'direct' then dp.delivered_up_to else o.delivered end,
         case when mine.kind = 'direct' then dp.read_up_to else o.read end,
         coalesce(lm.sent_at, mine.created_at),
         mine.title, mine.description, mine.avatar_path,
         coalesce(o.n, 0) + 1,
         case when mine.kind = 'group' then mine.role end,
         mine.posting, mine.info_editing,
         nullif(greatest(coalesce(mine.cleared_before, '-infinity'::timestamptz),
                         coalesce(mine.cleared_at, '-infinity'::timestamptz)), '-infinity'::timestamptz),
         cr.requested_by, cr.expires_at, coalesce(cr.then_delete, false),
         mine.read_erase_seconds,
         mine.secret_at is not null,
         coalesce(mine.announcement, false)
    from mine
    left join direct_peer dp on dp.conversation_id = mine.id
    left join public.profiles p on p.id = dp.user_id
    left join last_msg lm on lm.conversation_id = mine.id
    left join unread u on u.conversation_id = mine.id
    left join others o on o.conversation_id = mine.id
    left join private.clear_requests cr on cr.conversation_id = mine.id and cr.expires_at > now()
   -- Une discussion 1:1 vide n'apparaît que chez la personne qui l'a créée, sauf si elle a
   -- été vidée ou qu'une demande est en cours ; un groupe apparaît toujours.
   -- Lot 7.2b1 : une discussion supprimée chez moi ne revient qu'avec un nouveau message.
   where (lm.id is not null or mine.created_by = v_uid or mine.kind = 'group'
      or mine.cleared_before is not null or mine.cleared_at is not null or cr.conversation_id is not null)
     and (mine.hidden_at is null or lm.id is not null)
   order by (mine.pinned_at is not null) desc, coalesce(lm.sent_at, mine.created_at) desc;
end;
$function$;

CREATE OR REPLACE FUNCTION public.list_conversation_media(p_conversation_id uuid)
 RETURNS TABLE(message_id uuid, sender_id uuid, kind text, media_path text, media_duration_ms integer, media_width integer, media_height integer, sent_at timestamp with time zone, expires_at timestamp with time zone)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
#variable_conflict use_column
declare
  v_uid   uuid := private.require_member(p_conversation_id);
  v_since timestamptz := private.member_since(p_conversation_id, v_uid);
begin
  return query
  select m.id, m.sender_id, m.kind, m.media_path, m.media_duration_ms, m.media_width, m.media_height,
         m.sent_at, m.expires_at
    from public.messages m
   where m.conversation_id = p_conversation_id
     and m.kind in ('photo', 'video', 'voice', 'document')
     and m.media_path is not null
     and m.deleted_at is null
     and m.expires_at > now()
     and m.sent_at >= v_since
     and not exists (select 1 from public.message_hidden h where h.message_id = m.id and h.user_id = v_uid)
   order by m.sent_at desc
   limit 200;
end;
$function$;

CREATE OR REPLACE FUNCTION public.report(p_reason text, p_reported_user_id uuid DEFAULT NULL::uuid, p_conversation_id uuid DEFAULT NULL::uuid, p_message_id uuid DEFAULT NULL::uuid, p_details text DEFAULT NULL::text, p_include_message boolean DEFAULT false, p_tech_log text DEFAULT NULL::text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_uid      uuid := private.require_active_user();
  v_msg      public.messages%rowtype;
  v_evidence jsonb;
  v_id       uuid;
  v_details  text := nullif(btrim(coalesce(p_details, '')), '');
  v_purge    timestamptz := now() + make_interval(days => private.policy_int('report_retention_days'));
begin
  perform private.consume_rate_limit(v_uid, 'report',
    private.policy_int('report_daily_limit'), interval '1 day');

  if p_reason is null or p_reason not in
     ('spam', 'harassment', 'inappropriate', 'threat', 'impersonation', 'other', 'support') then
    raise exception 'REPORT_INVALID' using errcode = 'P0001';
  end if;
  if v_details is not null and char_length(v_details) > 1000 then
    raise exception 'REPORT_INVALID' using errcode = 'P0001';
  end if;

  -- Lot 6.1 : journal technique joint (assistance seulement, 16 000 caractères au plus).
  if p_tech_log is not null and (p_reason <> 'support' or char_length(p_tech_log) > 16000) then
    raise exception 'REPORT_INVALID' using errcode = 'P0001';
  end if;
  if p_reason = 'support' then
    if p_reported_user_id is not null or p_message_id is not null or v_details is null then
      raise exception 'REPORT_INVALID' using errcode = 'P0001';
    end if;
  elsif p_reported_user_id is null then
    -- Signaler un groupe : en être membre ; ni message ni personne visée.
    if p_conversation_id is null or p_message_id is not null
       or not exists (select 1 from public.conversations c where c.id = p_conversation_id and c.kind = 'group')
       or not private.is_member(p_conversation_id, v_uid) then
      raise exception 'REPORT_INVALID' using errcode = 'P0001';
    end if;
  else
    if p_reported_user_id = v_uid then
      raise exception 'REPORT_INVALID' using errcode = 'P0001';
    end if;
    if p_conversation_id is not null and not private.is_member(p_conversation_id, v_uid) then
      raise exception 'NOT_MEMBER' using errcode = 'P0001';
    end if;
    if p_message_id is not null then
      v_msg := private.visible_message(p_message_id, v_uid);
      if v_msg.kind not in ('text', 'voice', 'photo', 'video', 'document') or v_msg.sender_id is distinct from p_reported_user_id
         or v_msg.conversation_id is distinct from p_conversation_id then
        raise exception 'REPORT_INVALID' using errcode = 'P0001';
      end if;
      select r.id into v_id from private.reports r
       where r.reporter_id = v_uid and r.message_id = p_message_id;
      if v_id is not null then
        return v_id;
      end if;
      if coalesce(p_include_message, false) and v_msg.deleted_at is null then
        v_evidence := jsonb_build_object(
          'kind', v_msg.kind, 'body', v_msg.body, 'sent_at', v_msg.sent_at,
          'sender_id', v_msg.sender_id, 'conversation_id', v_msg.conversation_id,
          'copied_at', now());
        if v_msg.media_path is not null then
          v_evidence := v_evidence || jsonb_build_object(
            'media_path', v_msg.media_path, 'duration_ms', v_msg.media_duration_ms);
          update private.media_objects
             set report_hold_until = greatest(coalesce(report_hold_until, v_purge), v_purge)
           where path = v_msg.media_path;
        end if;
      end if;
    end if;
  end if;

  insert into private.reports
    (reporter_id, reported_user_id, conversation_id, message_id, reason, details, evidence, purge_after,
     tech_log)
  values
    (v_uid, p_reported_user_id, p_conversation_id, p_message_id, p_reason, v_details, v_evidence, v_purge,
     nullif(btrim(coalesce(p_tech_log, '')), ''))
  returning id into v_id;
  return v_id;
end;
$function$;

CREATE OR REPLACE FUNCTION public.console_stats_extra(p_days integer DEFAULT 30)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_uid   uuid := private.require_console('{owner}');
  v_days  integer := least(greatest(coalesce(p_days, 30), 7), 90);
  v_today date := (now() at time zone 'utc')::date;
begin
  perform private.admin_log(v_uid, 'stats_extra', null);
  return jsonb_build_object(
    -- Rétention : comptes revenus au moins 1, 7, 30 jours après l'inscription (parmi ceux
    -- inscrits depuis assez longtemps), par semaine d'inscription (8 dernières semaines).
    'retention', (
      with u as (
        select pr.id, pr.created_at,
               greatest(coalesce((select max(d.last_seen_at) from public.devices d where d.user_id = pr.id), pr.created_at),
                        coalesce((select p.last_seen_at from private.presence p where p.user_id = pr.id), pr.created_at)) as seen
          from public.profiles pr
         where pr.deleted_at is null and pr.created_at > date_trunc('week', now()) - interval '7 weeks'
      )
      select coalesce(jsonb_agg(jsonb_build_object(
               'week', w.week, 'signups', w.n,
               'd1', w.e1, 'r1', w.r1, 'd7', w.e7, 'r7', w.r7, 'd30', w.e30, 'r30', w.r30) order by w.week desc), '[]'::jsonb)
        from (select (date_trunc('week', u.created_at at time zone 'utc'))::date as week, count(*) as n,
                     count(*) filter (where u.created_at <= now() - interval '1 day') as e1,
                     count(*) filter (where u.created_at <= now() - interval '1 day' and u.seen >= u.created_at + interval '1 day') as r1,
                     count(*) filter (where u.created_at <= now() - interval '7 days') as e7,
                     count(*) filter (where u.created_at <= now() - interval '7 days' and u.seen >= u.created_at + interval '7 days') as r7,
                     count(*) filter (where u.created_at <= now() - interval '30 days') as e30,
                     count(*) filter (where u.created_at <= now() - interval '30 days' and u.seen >= u.created_at + interval '30 days') as r30
                from u group by 1) w),
    -- Langue des téléphones actifs ces 30 derniers jours.
    'languages', coalesce((select jsonb_object_agg(x.lang, x.n) from (
        select coalesce(d.language, 'unknown') as lang, count(*) as n
          from public.devices d
          join public.profiles pr on pr.id = d.user_id and pr.deleted_at is null
         where d.revoked_at is null and d.last_seen_at > now() - interval '30 days'
         group by 1) x), '{}'::jsonb),
    -- Usage des fonctions par jour.
    'usage', (
      with days as (
        select generate_series(v_today - (v_days - 1), v_today, interval '1 day')::date as day)
      select jsonb_agg(jsonb_build_object('day', d.day, 'values', coalesce((
               select jsonb_object_agg(st.metric, st.value) from private.daily_stats st
                where st.day = d.day and st.metric in (
                  'messages_text', 'messages_voice', 'messages_photo', 'messages_video', 'messages_document', 'messages_gif',
                  'messages_sticker', 'messages_poll', 'calls_audio', 'calls_video',
                  'group_calls_audio', 'group_calls_video')), '{}'::jsonb)) order by d.day)
        from days d));
end;
$function$;

CREATE OR REPLACE FUNCTION private.abandon_reservation(p_path text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v private.media_objects%rowtype;
begin
  select * into v from private.media_objects where path = p_path for update;
  if not found or v.state not in ('reserved', 'uploaded') then
    return;
  end if;
  if v.bucket = 'photos' and v.owner_id is not null and v.quota_day is not null then
    update private.photo_quota_daily
       set used = greatest(used - 1, 0), updated_at = now()
     where user_id = v.owner_id and quota_day = v.quota_day;
  end if;
  -- Lot 7.6 : document refusé ou abandonné avant acceptation, remboursé aussi.
  if v.bucket = 'documents' and v.owner_id is not null and v.quota_day is not null then
    update private.document_quota_daily
       set used = greatest(used - 1, 0), updated_at = now()
     where user_id = v.owner_id and quota_day = v.quota_day;
  end if;
  -- Lot 7.5 : vidéo refusée ou abandonnée avant acceptation, remboursée aussi.
  if v.bucket = 'videos' and v.owner_id is not null and v.quota_day is not null then
    update private.video_quota_daily
       set used = greatest(used - 1, 0), updated_at = now()
     where user_id = v.owner_id and quota_day = v.quota_day;
  end if;
  update private.media_objects
     set state = 'purge', owner_id = null, purge_requested_at = now()
   where path = p_path;
end;
$function$;

CREATE OR REPLACE FUNCTION private.purge_expired()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_count integer;
  r       record;
begin
  delete from public.messages where expires_at <= now();
  get diagnostics v_count = row_count;
  for r in
    select o.path from private.media_objects o
     where o.state in ('reserved', 'uploaded') and o.created_at < now() - interval '1 hour'
  loop
    perform private.abandon_reservation(r.path);
  end loop;
  delete from private.rate_limit_hits where window_start < now() - interval '1 day';
  delete from private.reports where purge_after <= now();
  delete from private.photo_quota_daily where quota_day < private.quota_day() - 7;
  delete from private.video_quota_daily where quota_day < private.quota_day() - 7;
  delete from private.document_quota_daily where quota_day < private.quota_day() - 7;
  delete from private.group_invitations
   where (status <> 'pending' or expires_at <= now()) and created_at < now() - interval '30 days';
  delete from private.clear_requests where expires_at <= now();
  return v_count;
end;
$function$;

CREATE OR REPLACE FUNCTION private.harden_privileges()
 RETURNS void
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare
  r record;
begin
  for r in
    select p.oid::regprocedure as sig, n.nspname
      from pg_catalog.pg_proc p
      join pg_catalog.pg_namespace n on n.oid = p.pronamespace
     where n.nspname in ('public', 'private')
       and not exists (select 1 from pg_catalog.pg_depend d
                        where d.objid = p.oid and d.deptype = 'e')
  loop
    execute format('revoke all on function %s from public, anon', r.sig);
    if r.nspname = 'private' then
      execute format('revoke all on function %s from authenticated', r.sig);
    end if;
  end loop;
  grant execute on function private.session_is_active() to authenticated;
  grant execute on function private.is_member(uuid, uuid) to authenticated;
  grant execute on function private.shares_conversation(uuid, uuid) to authenticated;
  grant execute on function private.can_see_message(uuid, timestamptz, uuid) to authenticated;
  grant execute on function private.can_read_voice(text) to authenticated;
  grant execute on function private.can_read_photo(text) to authenticated;
  grant execute on function private.can_read_avatar(text) to authenticated;
  grant execute on function private.can_read_evidence(text) to authenticated;
  grant execute on function private.can_read_gif(text) to authenticated;
  grant execute on function private.can_read_preview(text) to authenticated;
  grant execute on function private.can_read_sticker(text) to authenticated;
  grant execute on function private.can_read_video(text) to authenticated;
  grant execute on function private.can_read_document(text) to authenticated;
  execute 'revoke all on all tables in schema private from public, anon, authenticated';
end;
$function$;

-- 7. Lecture des messages : taille d'un document aussi
CREATE OR REPLACE FUNCTION public.get_messages(p_conversation_id uuid, p_since timestamp with time zone DEFAULT NULL::timestamp with time zone, p_before timestamp with time zone DEFAULT NULL::timestamp with time zone, p_limit integer DEFAULT 50)
 RETURNS TABLE(id uuid, sender_id uuid, sender_name text, kind text, body text, reply_to_id uuid, reply_preview text, reply_kind text, sent_at timestamp with time zone, expires_at timestamp with time zone, edited_at timestamp with time zone, deleted_at timestamp with time zone, updated_at timestamp with time zone, reactions jsonb, media_path text, media_duration_ms integer, media_width integer, media_height integer, media_waveform smallint[], mentions uuid[], view_once boolean, opened boolean, opened_count integer, link_preview jsonb, read_erase_seconds integer, poll jsonb, media_bytes integer)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
#variable_conflict use_column
declare
  v_uid   uuid := private.require_member(p_conversation_id);
  v_since timestamptz := private.member_since(p_conversation_id, v_uid);
  v_limit int  := least(greatest(coalesce(p_limit, 50), 1), 200);
  v_hide  boolean := private.hides_members(p_conversation_id, v_uid);
begin
  return query
  select m.id, m.sender_id, sp.display_name, m.kind, m.body, m.reply_to_id,
         case when r.id is not null and r.expires_at > now() and r.deleted_at is null
                   and r.sent_at >= v_since
              then left(r.body, 120) end,
         case when r.id is not null and r.expires_at > now() and r.deleted_at is null
                   and r.sent_at >= v_since
              then r.kind end,
         m.sent_at, least(m.expires_at, er.erase_at), m.edited_at, m.deleted_at, m.updated_at,
         coalesce((select jsonb_agg(jsonb_build_object(
                    -- Lot 10.5 : dans un groupe « Annonces », un membre ne voit pas qui a réagi.
                    'user_id', case when v_hide and x.user_id <> v_uid
                                         and private.member_role(p_conversation_id, x.user_id) not in ('owner', 'admin')
                                    then null else x.user_id end,
                    'emoji', x.emoji)
                                    order by x.created_at)
                     from public.message_reactions x where x.message_id = m.id), '[]'::jsonb),
         -- Vue unique : le fichier n'est lisible que par un destinataire qui vient de l'ouvrir.
         case when m.view_once and not private.view_once_readable(m.id, m.sender_id, v_uid)
              then null else m.media_path end,
         m.media_duration_ms, m.media_width, m.media_height, m.media_waveform,
         case when m.deleted_at is null then
           coalesce((select array_agg(mm.user_id order by mm.user_id)
                       from private.message_mentions mm where mm.message_id = m.id), '{}'::uuid[])
         else '{}'::uuid[] end,
         m.view_once,
         exists (select 1 from private.view_once_opens o where o.message_id = m.id and o.user_id = v_uid),
         case when m.view_once and m.sender_id = v_uid then
           (select count(*)::int from private.view_once_opens o where o.message_id = m.id)
         end,
         case when m.deleted_at is null then
           (select jsonb_build_object('url', lp.url, 'title', lp.title, 'description', lp.description,
                                      'site', lp.site, 'image_path', lp.image_path,
                                      'image_width', lp.image_width, 'image_height', lp.image_height)
              from private.link_previews lp where lp.message_id = m.id)
         end,
         m.read_erase_seconds,
         case when m.kind = 'poll' and m.deleted_at is null then private.poll_state(m.id, v_uid) end,
         -- Lot 7.5 et 7.6 : taille d'une vidéo ou d'un document (« Télécharger · 6,2 Mo »).
         case when m.kind in ('video', 'document') and m.media_path is not null then
           (select o.bytes from private.media_objects o where o.path = m.media_path)
         end
    from public.messages m
    left join private.read_erasures er on er.message_id = m.id and er.user_id = v_uid
    left join public.messages r on r.id = m.reply_to_id
    left join public.profiles sp on sp.id = m.sender_id and sp.deleted_at is null
   where m.conversation_id = p_conversation_id
     and m.expires_at > now()
     and (er.erase_at is null or er.erase_at > now())
     and m.sent_at >= v_since
     and not exists (select 1 from public.message_hidden h where h.message_id = m.id and h.user_id = v_uid)
     and not (v_hide and m.kind = 'system'
              and private.hidden_member_event(m.conversation_id, m.sender_id, m.body, v_uid))
     and (p_since is null or m.updated_at > p_since)
     and (p_before is null or m.sent_at < p_before)
   order by
     case when p_since is not null then m.updated_at end asc,
     case when p_since is null then m.sent_at end desc
   limit v_limit;
end;
$function$;

select private.harden_privileges();
revoke all on all tables in schema private from public, anon, authenticated;
grant execute on function private.can_read_document(text) to authenticated;
grant execute on function public.get_messages(uuid, timestamptz, timestamptz, integer) to authenticated;
grant execute on function public.get_document_quota() to authenticated;
grant execute on function public.prepare_document_message(uuid, uuid, integer) to authenticated;
grant execute on function public.document_upload_target(uuid) to authenticated;
grant execute on function public.send_document_message(uuid, uuid, text, uuid, integer) to authenticated;
revoke all on function public.document_limits() from public, anon, authenticated;
grant execute on function public.document_limits() to service_role;
revoke all on function public.commit_document_upload(text, integer) from public, anon, authenticated;
grant execute on function public.commit_document_upload(text, integer) to service_role;
