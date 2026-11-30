-- Lot 7.5-bis : réglages des vidéos dans la console (demande du 30/11/2026).
--   * « Taille maximale d'une vidéo » quitte « Avancé » pour « Médias », à côté du nombre de
--     vidéos par jour et de la durée ; elle se règle par pas d'1 Mo dans l'application ;
--   * exceptions (Pilotage) : nombre de vidéos par jour pour un compte, vidéos permises ou
--     non dans un groupe (comme les photos).

update private.policy_definitions
   set category = 'media', advanced = false, sort_order = 27
 where key = 'video_max_bytes';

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
  if not ((p_scope = 'user' and p_key in ('photo_daily_limit', 'video_daily_limit', 'group_create_enabled', 'calls_video_enabled'))
          or (p_scope = 'group' and p_key in ('group_max_members', 'photo_enabled', 'video_upload_enabled', 'link_preview_enabled')))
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

CREATE OR REPLACE FUNCTION public.prepare_video_message(p_conversation_id uuid, p_client_msg_id uuid, p_bytes integer)
 RETURNS TABLE(path text, state text, message_id uuid, remaining integer)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
#variable_conflict use_column
declare
  v_uid   uuid := private.require_member(p_conversation_id);
  v_msg   public.messages%rowtype;
  v_row   private.media_objects%rowtype;
  v_path  text;
  v_day   date := private.quota_day();
  -- Lot 7.5-bis : exception possible pour un compte (console, Pilotage).
  v_limit integer := (private.user_policy(auth.uid(), 'video_daily_limit') #>> '{}')::integer;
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

  if not (private.group_policy(p_conversation_id, 'video_upload_enabled') #>> '{}')::boolean then
    raise exception 'FEATURE_DISABLED' using errcode = 'P0001', detail = 'video_upload_enabled';
  end if;
  perform private.check_can_post(p_conversation_id, v_uid);
  if p_bytes is null or p_bytes < 1 then
    raise exception 'BODY_INVALID' using errcode = 'P0001';
  end if;
  if p_bytes > private.policy_int('video_max_bytes') then
    raise exception 'MEDIA_TOO_LARGE' using errcode = 'P0001';
  end if;

  insert into private.media_objects (path, bucket, owner_id, conversation_id, client_msg_id, quota_day)
  values (p_conversation_id::text || '/' || gen_random_uuid()::text || '.mp4', 'videos',
          v_uid, p_conversation_id, p_client_msg_id, v_day)
  on conflict (owner_id, client_msg_id) do nothing
  returning private.media_objects.path into v_path;

  if v_path is not null then
    -- Débit atomique : jamais « compter puis insérer ». Échec : tout est annulé.
    insert into private.video_quota_daily as q (user_id, quota_day, used)
    values (v_uid, v_day, 1)
    on conflict (user_id, quota_day) do update
      set used = q.used + 1, updated_at = now()
      where q.used < v_limit
    returning q.used into v_used;
    if v_used is null or v_used > v_limit then
      raise exception 'VIDEO_QUOTA_REACHED' using errcode = 'P0001';
    end if;
  end if;

  select * into v_row from private.media_objects o
   where o.owner_id = v_uid and o.client_msg_id = p_client_msg_id;
  if v_row.conversation_id is distinct from p_conversation_id or v_row.bucket <> 'videos' then
    raise exception 'IDEMPOTENCY_CONFLICT' using errcode = 'P0001';
  end if;
  return query
    select v_row.path, v_row.state, null::uuid,
           greatest(v_limit - coalesce((select q.used from private.video_quota_daily q
                                         where q.user_id = v_uid and q.quota_day = v_day), 0), 0);
end;
$function$;

CREATE OR REPLACE FUNCTION public.get_video_quota()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_uid   uuid := private.require_active_user();
  v_day   date := private.quota_day();
  v_limit integer := (private.user_policy(v_uid, 'video_daily_limit') #>> '{}')::integer;
  v_used  integer := coalesce((select q.used from private.video_quota_daily q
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
$function$;
