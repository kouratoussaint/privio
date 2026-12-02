-- Lot 5.11 (ADR-068) : la console a la main sur les comptes et les groupes.
-- Décisions du 02/12/2026 : A1 (comptes : nom et description, restrictions, effacer les
-- messages, supprimer), B1 (groupes : membres et rôles, propriété, nom, description, photo,
-- réglages, vider les messages), C1 (la console efface sans jamais lire), D1 (propriétaire
-- seul pour l'irréversible ou le sensible ; modérateurs pour le reste ; motif et journal
-- toujours). Les comptes de l'équipe restent protégés.

-- ---------------------------------------------------------------------------
-- 0. Événement de groupe signé « Privio » (aucun membre comme auteur)
-- ---------------------------------------------------------------------------
create or replace function private.console_group_event(
  p_conversation_id uuid, p_event text, p_target uuid default null, p_value text default null
)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_ttl  integer := private.effective_ttl(p_conversation_id);
  v_body jsonb := jsonb_build_object('e', p_event, 'a', 'Privio');
  v_at   timestamptz := clock_timestamp();
begin
  if p_target is not null then
    v_body := v_body || jsonb_build_object('t',
      coalesce((select p.display_name from public.profiles p where p.id = p_target), 'Un membre'));
  end if;
  if p_value is not null then
    v_body := v_body || jsonb_build_object('v', p_value);
  end if;
  insert into public.messages (conversation_id, sender_id, client_msg_id, kind, body, sent_at, expires_at)
  values (p_conversation_id, null, gen_random_uuid(), 'system', v_body::text, v_at,
          v_at + make_interval(secs => v_ttl));
  update public.conversations set last_message_at = v_at where id = p_conversation_id;
  perform private.signal_members(p_conversation_id, 'message');
end;
$$;

-- Motif obligatoire (3 à 500 caractères), comme pour les autres décisions.
create or replace function private.console_note(p_note text)
returns text
language plpgsql
immutable
set search_path = ''
as $$
declare
  v text := btrim(coalesce(p_note, ''));
begin
  if char_length(v) < 3 or char_length(v) > 500 then
    raise exception 'MODERATION_NOTE_REQUIRED' using errcode = 'P0001';
  end if;
  return v;
end;
$$;

-- Compte visé : existant, non supprimé, hors équipe. Renvoie son @identifiant.
create or replace function private.console_target(p_user_id uuid)
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v text;
begin
  select p.handle into v from public.profiles p where p.id = p_user_id and p.deleted_at is null;
  if v is null then
    raise exception 'USER_NOT_FOUND' using errcode = 'P0001';
  end if;
  if private.is_console_admin(p_user_id) then
    raise exception 'ADMIN_PROTECTED' using errcode = 'P0001';
  end if;
  return v;
end;
$$;

-- ---------------------------------------------------------------------------
-- A. Comptes
-- ---------------------------------------------------------------------------
-- Nom affiché et description (« À propos ») ; propriétaire et modérateurs. p_about : null
-- = inchangé, '' = effacé (la console ne voit pas l'« À propos » actuel).
create or replace function public.console_update_profile(
  p_user_id uuid, p_display_name text, p_about text, p_note text
)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_uid    uuid := private.require_console('{owner,moderator}');
  v_note   text := private.console_note(p_note);
  v_handle text := private.console_target(p_user_id);
  v_name   text := btrim(coalesce(p_display_name, ''));
  v_about  text := nullif(btrim(coalesce(p_about, '')), '');
begin
  if char_length(v_name) not between 1 and 40 or char_length(coalesce(v_about, '')) > 140 then
    raise exception 'PROFILE_INVALID' using errcode = 'P0001';
  end if;
  update public.profiles
     set display_name = v_name,
         about = case when p_about is null then about else v_about end,
         updated_at = now()
   where id = p_user_id;
  perform private.admin_log(v_uid, 'profile_edit', jsonb_build_object(
    'user_id', p_user_id, 'handle', v_handle, 'note', v_note));
  perform private.signal_user(p_user_id, null, 'moderation');
end;
$$;

-- Restrictions sans suspension : plus de médias (photos, vocaux, vidéos, documents, GIF,
-- autocollants), plus de création de groupes ; pour un temps ou sans limite.
create table if not exists private.account_restrictions (
  user_id    uuid        primary key references auth.users (id) on delete cascade,
  no_media   boolean     not null default false,
  no_groups  boolean     not null default false,
  until      timestamptz,
  note       text        not null check (char_length(note) between 3 and 500),
  set_by     uuid        references auth.users (id) on delete set null,
  set_at     timestamptz not null default now()
);
revoke all on private.account_restrictions from public, anon, authenticated;

create or replace function private.is_restricted(p_uid uuid, p_what text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from private.account_restrictions r
     where r.user_id = p_uid and (r.until is null or r.until > now())
       and case p_what when 'media' then r.no_media when 'groups' then r.no_groups else false end);
$$;

create or replace function public.console_restriction(p_user_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  perform private.require_console('{owner,moderator,support}');
  return (select jsonb_build_object('no_media', r.no_media, 'no_groups', r.no_groups,
                                    'until', r.until, 'note', r.note, 'set_at', r.set_at)
            from private.account_restrictions r
           where r.user_id = p_user_id and (r.until is null or r.until > now()));
end;
$$;

-- Pose ou modifie (au moins une restriction) ou lève (aucune) ; p_days : null = sans limite.
create or replace function public.console_set_restriction(
  p_user_id uuid, p_no_media boolean, p_no_groups boolean, p_days integer, p_note text
)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_uid    uuid := private.require_console('{owner,moderator}');
  v_note   text := private.console_note(p_note);
  v_handle text := private.console_target(p_user_id);
begin
  if p_days is not null and p_days not between 1 and 365 then
    raise exception 'BODY_INVALID' using errcode = 'P0001';
  end if;
  if not coalesce(p_no_media, false) and not coalesce(p_no_groups, false) then
    delete from private.account_restrictions where user_id = p_user_id;
  else
    insert into private.account_restrictions (user_id, no_media, no_groups, until, note, set_by)
    values (p_user_id, coalesce(p_no_media, false), coalesce(p_no_groups, false),
            case when p_days is null then null else now() + make_interval(days => p_days) end,
            v_note, v_uid)
    on conflict (user_id) do update
      set no_media = excluded.no_media, no_groups = excluded.no_groups, until = excluded.until,
          note = excluded.note, set_by = excluded.set_by, set_at = now();
  end if;
  perform private.admin_log(v_uid, 'restriction', jsonb_build_object(
    'user_id', p_user_id, 'handle', v_handle, 'no_media', coalesce(p_no_media, false),
    'no_groups', coalesce(p_no_groups, false), 'days', p_days, 'note', v_note));
  perform private.signal_user(p_user_id, null, 'moderation');
end;
$$;

-- Garde-fous côté serveur : réservation d'un média, message média, création de groupe.
create or replace function private.restriction_guard_media_objects()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.owner_id is not null
     and new.bucket in ('voice', 'photos', 'videos', 'documents', 'gifs', 'stickers')
     and private.is_restricted(new.owner_id, 'media') then
    raise exception 'ACCOUNT_RESTRICTED' using errcode = 'P0001', detail = 'media';
  end if;
  return new;
end;
$$;

drop trigger if exists media_objects_restriction_guard on private.media_objects;
create trigger media_objects_restriction_guard before insert on private.media_objects
  for each row execute function private.restriction_guard_media_objects();

create or replace function private.restriction_guard_messages()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.sender_id is not null
     and new.kind in ('voice', 'photo', 'video', 'document', 'gif', 'sticker')
     and private.is_restricted(new.sender_id, 'media') then
    raise exception 'ACCOUNT_RESTRICTED' using errcode = 'P0001', detail = 'media';
  end if;
  return new;
end;
$$;

drop trigger if exists messages_restriction_guard on public.messages;
create trigger messages_restriction_guard before insert on public.messages
  for each row execute function private.restriction_guard_messages();

create or replace function private.restriction_guard_groups()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.kind = 'group' and private.is_restricted(coalesce(new.created_by, auth.uid()), 'groups') then
    raise exception 'ACCOUNT_RESTRICTED' using errcode = 'P0001', detail = 'groups';
  end if;
  return new;
end;
$$;

drop trigger if exists conversations_restriction_guard on public.conversations;
create trigger conversations_restriction_guard before insert on public.conversations
  for each row execute function private.restriction_guard_groups();

-- Effacer tous les messages envoyés par un compte, sans les lire (propriétaire seul).
create or replace function public.console_clear_account_messages(p_user_id uuid, p_note text)
returns integer
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_uid    uuid := private.require_console('{owner}');
  v_note   text := private.console_note(p_note);
  v_handle text := private.console_target(p_user_id);
  v_n      integer;
  r        record;
begin
  for r in
    select distinct m.conversation_id from public.messages m
     where m.sender_id = p_user_id and m.kind <> 'system'
  loop
    perform private.signal_members(r.conversation_id, 'message_changed');
  end loop;
  delete from public.messages where sender_id = p_user_id and kind <> 'system';
  get diagnostics v_n = row_count;
  perform private.admin_log(v_uid, 'messages_clear', jsonb_build_object(
    'scope', 'account', 'user_id', p_user_id, 'handle', v_handle, 'count', v_n, 'note', v_note));
  return v_n;
end;
$$;

-- Supprimer définitivement un compte (propriétaire seul ; confirmation « SUPPRIMER »).
-- Mêmes effets que la suppression par la personne : messages envoyés effacés, groupes
-- confiés à un autre membre, numéro libéré.
create or replace function public.console_delete_account(p_user_id uuid, p_confirmation text, p_note text)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_uid    uuid := private.require_console('{owner}');
  v_note   text := private.console_note(p_note);
  v_handle text := private.console_target(p_user_id);
  r        record;
begin
  if p_confirmation is distinct from 'SUPPRIMER' then
    raise exception 'CONFIRMATION_REQUIRED' using errcode = 'P0001';
  end if;
  perform private.admin_log(v_uid, 'account_delete', jsonb_build_object(
    'user_id', p_user_id, 'handle', v_handle, 'note', v_note));
  for r in
    select distinct m.conversation_id from public.conversation_members m where m.user_id = p_user_id
  loop
    perform private.signal_members(r.conversation_id, 'message_changed');
  end loop;
  delete from public.messages where sender_id = p_user_id;
  delete from auth.users where id = p_user_id;
end;
$$;

-- ---------------------------------------------------------------------------
-- B. Groupes
-- ---------------------------------------------------------------------------
-- Fiche d'un groupe : ce qui existait, plus description, réglages et photo.
create or replace function private.console_group_json(p_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'id', c.id, 'title', c.title, 'announcement', c.announcement, 'posting', c.posting,
    'closed', c.posting = 'closed', 'created_at', c.created_at,
    'last_activity', (c.last_message_at at time zone 'utc')::date,
    'description', c.description, 'info_editing', c.info_editing,
    'read_erase_seconds', c.read_erase_seconds, 'has_photo', c.avatar_path is not null,
    'members', (select count(*) from public.conversation_members m
                 where m.conversation_id = c.id and m.left_at is null),
    'admins', (select count(*) from public.conversation_members m
                where m.conversation_id = c.id and m.left_at is null and m.role in ('owner', 'admin')),
    'owner_id', (select m.user_id from public.conversation_members m
                  where m.conversation_id = c.id and m.left_at is null and m.role = 'owner' limit 1),
    'owner_handle', (select p.handle from public.conversation_members m
                       join public.profiles p on p.id = m.user_id
                      where m.conversation_id = c.id and m.left_at is null and m.role = 'owner' limit 1),
    'reports_open', (select count(*) from private.reports r
                      where r.conversation_id = c.id and r.status in ('open', 'reviewing')
                        and r.reason <> 'support'),
    'reports_90d', (select count(*) from private.reports r
                     where r.conversation_id = c.id and r.reason <> 'support'
                       and r.created_at > now() - interval '90 days'))
    from public.conversations c
   where c.id = p_id and c.kind = 'group';
$$;

-- Membres d'un groupe et leurs rôles (jamais de numéro ni de message).
create or replace function public.console_group_members(p_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  perform private.require_console('{owner,moderator}');
  if not exists (select 1 from public.conversations c where c.id = p_id and c.kind = 'group') then
    raise exception 'GROUP_NOT_FOUND' using errcode = 'P0001';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'user_id', m.user_id, 'handle', p.handle, 'display_name', p.display_name,
             'role', m.role, 'joined_at', m.joined_at,
             'protected', private.is_console_admin(m.user_id))
             order by case m.role when 'owner' then 0 when 'admin' then 1 else 2 end, p.display_name)
      from public.conversation_members m
      join public.profiles p on p.id = m.user_id
     where m.conversation_id = p_id and m.left_at is null),
    '[]'::jsonb);
end;
$$;

-- p_action : 'remove' (retirer), 'admin' (nommer administrateur), 'member' (retirer le
-- rôle d'administrateur), 'owner' (transférer la propriété : propriétaire de la console seul).
create or replace function public.console_group_member(
  p_id uuid, p_user_id uuid, p_action text, p_note text
)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_uid   uuid := private.require_console(case when p_action = 'owner' then '{owner}'::text[]
                                               else '{owner,moderator}'::text[] end);
  v_note  text := private.console_note(p_note);
  v_role  text;
  v_owner uuid;
  v_title text;
begin
  if p_action not in ('remove', 'admin', 'member', 'owner') then
    raise exception 'MODERATION_INVALID' using errcode = 'P0001';
  end if;
  select c.title into v_title from public.conversations c where c.id = p_id and c.kind = 'group' for update;
  if v_title is null then
    raise exception 'GROUP_NOT_FOUND' using errcode = 'P0001';
  end if;
  v_role := private.member_role(p_id, p_user_id);
  if v_role is null then
    raise exception 'ROLE_INVALID' using errcode = 'P0001';
  end if;
  select m.user_id into v_owner from public.conversation_members m
   where m.conversation_id = p_id and m.left_at is null and m.role = 'owner' limit 1;

  if p_action = 'remove' then
    if private.is_console_admin(p_user_id) then
      raise exception 'ADMIN_PROTECTED' using errcode = 'P0001';
    end if;
    perform private.console_group_event(p_id, 'removed', p_user_id);
    update public.conversation_members set left_at = now(), role = 'member'
     where conversation_id = p_id and user_id = p_user_id;
    insert into private.group_removals (conversation_id, user_id) values (p_id, p_user_id)
    on conflict (conversation_id, user_id) do update set removed_at = now();
    perform private.signal_user(p_user_id, p_id, 'removed');
    -- Le propriétaire retiré : le plus ancien administrateur (sinon membre) prend la suite.
    if v_role = 'owner' then
      update public.conversation_members set role = 'owner'
       where conversation_id = p_id and user_id = (
         select m.user_id from public.conversation_members m
          where m.conversation_id = p_id and m.left_at is null
          order by case m.role when 'admin' then 0 else 1 end, m.joined_at limit 1)
      returning user_id into v_owner;
      if v_owner is not null then
        perform private.console_group_event(p_id, 'owner_changed', v_owner);
      end if;
    end if;
  elsif p_action in ('admin', 'member') then
    if v_role = 'owner' then
      raise exception 'ROLE_INVALID' using errcode = 'P0001';
    end if;
    if v_role <> p_action then
      update public.conversation_members set role = p_action
       where conversation_id = p_id and user_id = p_user_id;
      perform private.console_group_event(p_id,
        case p_action when 'admin' then 'admin_added' else 'admin_removed' end, p_user_id);
    end if;
  else
    if v_role <> 'owner' then
      update public.conversation_members set role = 'admin'
       where conversation_id = p_id and user_id = v_owner;
      update public.conversation_members set role = 'owner'
       where conversation_id = p_id and user_id = p_user_id;
      perform private.console_group_event(p_id, 'owner_changed', p_user_id);
    end if;
  end if;
  perform private.admin_log(v_uid, 'group_member', jsonb_build_object(
    'group', v_title, 'action', p_action,
    'handle', (select p.handle from public.profiles p where p.id = p_user_id), 'note', v_note));
  return private.console_group_json(p_id);
end;
$$;

-- Nom, description, photo retirée (null : inchangé).
create or replace function public.console_group_update(
  p_id uuid, p_title text, p_description text, p_remove_photo boolean, p_note text
)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_uid   uuid := private.require_console('{owner,moderator}');
  v_note  text := private.console_note(p_note);
  c       public.conversations%rowtype;
  v_title text := nullif(btrim(coalesce(p_title, '')), '');
  v_desc  text := btrim(coalesce(p_description, ''));
begin
  select * into c from public.conversations x where x.id = p_id and x.kind = 'group' for update;
  if not found then
    raise exception 'GROUP_NOT_FOUND' using errcode = 'P0001';
  end if;
  if v_title is not null and v_title is distinct from c.title then
    if char_length(v_title) > 60 then
      raise exception 'GROUP_TITLE_INVALID' using errcode = 'P0001';
    end if;
    update public.conversations set title = v_title where id = p_id;
    perform private.console_group_event(p_id, 'title', null, v_title);
  end if;
  if p_description is not null and nullif(v_desc, '') is distinct from c.description then
    if char_length(v_desc) > 300 then
      raise exception 'GROUP_DESCRIPTION_INVALID' using errcode = 'P0001';
    end if;
    update public.conversations set description = nullif(v_desc, '') where id = p_id;
    perform private.console_group_event(p_id, 'description');
  end if;
  if coalesce(p_remove_photo, false) and c.avatar_path is not null then
    update public.conversations set avatar_path = null where id = p_id;
    perform private.console_group_event(p_id, 'photo_removed');
  end if;
  perform private.admin_log(v_uid, 'group_update', jsonb_build_object(
    'group', coalesce(v_title, c.title), 'old_title', c.title, 'note', v_note));
  return private.console_group_json(p_id);
end;
$$;

-- Réglages : qui écrit ('all' | 'admins'), qui modifie les infos, effacer après lecture
-- (0 : coupé ; 30, 300, 3600). Null : inchangé. Groupe fermé : rouvrir d'abord.
create or replace function public.console_group_settings(
  p_id uuid, p_posting text, p_info_editing text, p_read_erase integer, p_note text
)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_uid  uuid := private.require_console('{owner,moderator}');
  v_note text := private.console_note(p_note);
  c      public.conversations%rowtype;
  v_ttl  integer;
begin
  if (p_posting is not null and p_posting not in ('all', 'admins'))
     or (p_info_editing is not null and p_info_editing not in ('all', 'admins'))
     or (p_read_erase is not null and p_read_erase not in (0, 30, 300, 3600)) then
    raise exception 'SETTING_INVALID' using errcode = 'P0001';
  end if;
  select * into c from public.conversations x where x.id = p_id and x.kind = 'group' for update;
  if not found then
    raise exception 'GROUP_NOT_FOUND' using errcode = 'P0001';
  end if;
  if c.posting = 'closed' then
    raise exception 'GROUP_CLOSED' using errcode = 'P0001';
  end if;
  if p_posting is not null and p_posting <> c.posting then
    update public.conversations set posting = p_posting where id = p_id;
    perform private.console_group_event(p_id, 'posting', null, p_posting);
  end if;
  if p_info_editing is not null and p_info_editing <> c.info_editing then
    update public.conversations set info_editing = p_info_editing where id = p_id;
    perform private.console_group_event(p_id, 'info_editing', null, p_info_editing);
  end if;
  if p_read_erase is not null and nullif(p_read_erase, 0) is distinct from c.read_erase_seconds then
    update public.conversations set read_erase_seconds = nullif(p_read_erase, 0), last_message_at = now()
     where id = p_id;
    v_ttl := private.effective_ttl(p_id);
    insert into public.messages (conversation_id, sender_id, client_msg_id, kind, body, sent_at, expires_at)
    values (p_id, null, gen_random_uuid(), 'system', 'erase:' || p_read_erase, now(),
            now() + make_interval(secs => v_ttl));
    perform private.signal_members(p_id, 'message');
  end if;
  perform private.admin_log(v_uid, 'group_settings', jsonb_build_object(
    'group', c.title, 'posting', p_posting, 'info_editing', p_info_editing,
    'read_erase', p_read_erase, 'note', v_note));
  return private.console_group_json(p_id);
end;
$$;

-- Vider les messages d'un groupe sans les lire (propriétaire seul).
create or replace function public.console_clear_group_messages(p_id uuid, p_note text)
returns integer
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_uid   uuid := private.require_console('{owner}');
  v_note  text := private.console_note(p_note);
  v_title text;
  v_n     integer;
begin
  select c.title into v_title from public.conversations c where c.id = p_id and c.kind = 'group' for update;
  if v_title is null then
    raise exception 'GROUP_NOT_FOUND' using errcode = 'P0001';
  end if;
  delete from public.messages where conversation_id = p_id;
  get diagnostics v_n = row_count;
  perform private.console_group_event(p_id, 'cleared');
  perform private.signal_members(p_id, 'message_changed');
  perform private.admin_log(v_uid, 'messages_clear', jsonb_build_object(
    'scope', 'group', 'group', v_title, 'count', v_n, 'note', v_note));
  return v_n;
end;
$$;

-- ---------------------------------------------------------------------------
-- Journal : rubriques des nouvelles actions
-- ---------------------------------------------------------------------------
create or replace function private.journal_type(p_action text)
returns text
language sql
immutable
set search_path = ''
as $$
  select case
    when p_action in ('account', 'account_search', 'account_list', 'lift',
                      'avatar_remove', 'handle_reset', 'profile_edit', 'restriction',
                      'account_delete') then 'accounts'
    when p_action in ('moderation', 'evidence', 'appeal') then 'reports'
    when p_action in ('group_close', 'group_reopen', 'group_delete', 'group_member',
                      'group_update', 'group_settings') then 'groups'
    when p_action = 'messages_clear' then 'groups'
    when p_action in ('policy', 'reserved_handle', 'template', 'site', 'signup_phones', 'signup_code',
                      'override', 'preset', 'scheduled_announcement') then 'settings'
    when p_action in ('two_step_reset', 'disconnect', 'console_device', 'export') then 'security'
    when p_action in ('team_add', 'team_role', 'team_remove') then 'team'
    when p_action = 'reply' then 'support'
    else 'views'
  end;
$$;

-- ---------------------------------------------------------------------------
-- Droits
-- ---------------------------------------------------------------------------
revoke all on function private.console_group_event(uuid, text, uuid, text) from public;
revoke all on function private.console_note(text) from public;
revoke all on function private.console_target(uuid) from public;
revoke all on function private.is_restricted(uuid, text) from public;

do $$
declare
  f text;
begin
  foreach f in array array[
    'public.console_update_profile(uuid, text, text, text)',
    'public.console_restriction(uuid)',
    'public.console_set_restriction(uuid, boolean, boolean, integer, text)',
    'public.console_clear_account_messages(uuid, text)',
    'public.console_delete_account(uuid, text, text)',
    'public.console_group_members(uuid)',
    'public.console_group_member(uuid, uuid, text, text)',
    'public.console_group_update(uuid, text, text, boolean, text)',
    'public.console_group_settings(uuid, text, text, integer, text)',
    'public.console_clear_group_messages(uuid, text)'
  ] loop
    execute format('revoke all on function %s from public, anon', f);
    execute format('grant execute on function %s to authenticated', f);
  end loop;
end;
$$;
