-- Lot 5.11 — Console : tous les droits sur les comptes et les groupes (sans jamais lire
-- les messages), rôles (propriétaire / modérateur), motif et journal obligatoires.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();
insert into private.policies (key, value) values ('connection_requests_required', 'false');
update private.runtime_settings set value = '+22670000001' where key = 'admin_phone_e164';

insert into auth.users (id, phone, phone_confirmed_at)
select ('00000000-0000-0000-0000-0000000000' || p || '1')::uuid, '2267000000' || n, now()
  from (values ('a', 1), ('b', 2), ('c', 3), ('d', 4), ('e', 5), ('f', 6)) as x(p, n);
insert into auth.sessions (id, user_id)
select ('00000000-0000-0000-0000-00000000' || repeat(p, 4))::uuid,
       ('00000000-0000-0000-0000-0000000000' || p || '1')::uuid
  from (values ('a'), ('b'), ('c'), ('d'), ('e'), ('f')) as x(p);
insert into public.profiles (id, handle, display_name)
select ('00000000-0000-0000-0000-0000000000' || p || '1')::uuid, h, n
  from (values ('a', 'admin_privio', 'Admin'), ('b', 'modo_bf', 'Modo'), ('c', 'aide_bf', 'Aide'),
               ('d', 'dani', 'Dani'), ('e', 'eli_bf', 'Eli'), ('f', 'fati', 'Fati')) as x(p, h, n);
insert into private.user_contacts (user_id, phone_e164, phone_verified_at)
select ('00000000-0000-0000-0000-0000000000' || p || '1')::uuid, '+2267000000' || n, now()
  from (values ('a', 1), ('b', 2), ('c', 3), ('d', 4), ('e', 5), ('f', 6)) as x(p, n)
on conflict (user_id) do update set phone_e164 = excluded.phone_e164;

create temporary table t (k text primary key, v text) on commit drop;
grant all on t to authenticated;
create function pg_temp.as_user(p char) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object(
    'sub', '00000000-0000-0000-0000-0000000000' || p || '1',
    'session_id', '00000000-0000-0000-0000-00000000' || repeat(p, 4),
    'role', 'authenticated')::text, true);
$$;
create function pg_temp.uid(p char) returns uuid language sql as $$
  select ('00000000-0000-0000-0000-0000000000' || p || '1')::uuid $$;
create function pg_temp.v(p_k text) returns text language sql as $$ select v from t where k = p_k $$;
grant execute on function pg_temp.as_user(char), pg_temp.uid(char), pg_temp.v(text) to authenticated;

-- Équipe : Modo (modérateur), Aide (assistance), deux étapes activées.
select pg_temp.as_user('a');
set local role authenticated;
select public.console_team_add('+22670000002', 'moderator');
select public.console_team_add('+22670000003', 'support');
reset role;
insert into private.two_step (user_id, pin_hash) values (pg_temp.uid('b'), 'x'), (pg_temp.uid('c'), 'x');
insert into private.two_step_sessions (session_id, user_id) values
  ('00000000-0000-0000-0000-00000000bbbb', pg_temp.uid('b')),
  ('00000000-0000-0000-0000-00000000cccc', pg_temp.uid('c'));

-- Groupe de Dani avec Eli et Fati ; quelques messages.
select pg_temp.as_user('d');
set local role authenticated;
insert into t values ('g', public.create_group('Marché du soir', 'Ventes du quartier',
  array[pg_temp.uid('e'), pg_temp.uid('f')])::text);
select pg_temp.as_user('e');
select public.respond_to_invitation(i.invitation_id, true) from public.list_my_invitations() i;
select pg_temp.as_user('f');
select public.respond_to_invitation(i.invitation_id, true) from public.list_my_invitations() i;
select public.send_message(pg_temp.v('g')::uuid, gen_random_uuid(), 'Bonjour à tous');
select pg_temp.as_user('e');
select public.send_message(pg_temp.v('g')::uuid, gen_random_uuid(), 'Message d''Eli');
insert into t values ('ef', public.start_direct_conversation(pg_temp.uid('f'))::text);
select public.send_message(pg_temp.v('ef')::uuid, gen_random_uuid(), 'Salut Fati');
reset role;

-- ---------------------------------------------------------------------------
-- A. Comptes
-- ---------------------------------------------------------------------------
select pg_temp.as_user('b');
set local role authenticated;
select throws_ok($$ select public.console_update_profile(pg_temp.uid('e'), 'Eli B.', 'Vendeuse', '') $$,
  'P0001', 'MODERATION_NOTE_REQUIRED', 'motif obligatoire');
select throws_ok($$ select public.console_update_profile(pg_temp.uid('e'), '', null, 'Nom injurieux') $$,
  'P0001', 'PROFILE_INVALID', 'nom vide refusé');
select lives_ok($$ select public.console_update_profile(pg_temp.uid('e'), 'Eli B.', 'Vendeuse', 'Nom injurieux') $$,
  'modérateur : nom et description modifiés');
select throws_ok($$ select public.console_update_profile(pg_temp.uid('a'), 'X', null, 'Essai interdit') $$,
  'P0001', 'ADMIN_PROTECTED', 'compte de l''équipe protégé');
reset role;
select is((select display_name || '|' || about from public.profiles where id = pg_temp.uid('e')),
  'Eli B.|Vendeuse', 'profil mis à jour');
select pg_temp.as_user('b');
set local role authenticated;
select public.console_update_profile(pg_temp.uid('e'), 'Eli', null, 'Nom rétabli');
reset role;
select is((select display_name || '|' || about from public.profiles where id = pg_temp.uid('e')),
  'Eli|Vendeuse', 'À propos inchangé si non fourni');

-- Restrictions : médias et groupes.
select pg_temp.as_user('c');
set local role authenticated;
select throws_ok($$ select public.console_set_restriction(pg_temp.uid('e'), true, false, 7, 'Spam de photos') $$,
  'P0001', 'ADMIN_REQUIRED', 'assistance : pas de restriction');
select pg_temp.as_user('b');
select lives_ok($$ select public.console_set_restriction(pg_temp.uid('e'), true, true, 7, 'Spam de photos') $$,
  'modérateur : restriction posée');
select is((public.console_restriction(pg_temp.uid('e')) ->> 'no_media')::boolean, true, 'médias coupés');
select ok((public.console_restriction(pg_temp.uid('e')) ->> 'until')::timestamptz > now() + interval '6 days',
  'pour 7 jours');
reset role;
select throws_ok($$ insert into private.media_objects (path, bucket, owner_id, conversation_id, client_msg_id)
  values ('x/eli.jpg', 'photos', pg_temp.uid('e'), pg_temp.v('ef')::uuid, gen_random_uuid()) $$,
  'P0001', 'ACCOUNT_RESTRICTED', 'réservation d''une photo refusée');
select lives_ok($$ insert into private.media_objects (path, bucket, owner_id, conversation_id, client_msg_id)
  values ('x/fati.jpg', 'photos', pg_temp.uid('f'), pg_temp.v('ef')::uuid, gen_random_uuid()) $$,
  'les autres comptes ne sont pas touchés');
select pg_temp.as_user('e');
set local role authenticated;
select throws_ok($$ select public.create_group('Nouveau', null, array[pg_temp.uid('f')]) $$,
  'P0001', 'ACCOUNT_RESTRICTED', 'création de groupe refusée');
select lives_ok($$ select public.send_message(pg_temp.v('ef')::uuid, gen_random_uuid(), 'Le texte reste permis') $$,
  'le texte reste permis');
select pg_temp.as_user('b');
select public.console_set_restriction(pg_temp.uid('e'), false, false, null, 'Levée après échange');
select is(public.console_restriction(pg_temp.uid('e')), null, 'restriction levée');
reset role;
select is(private.is_restricted(pg_temp.uid('e'), 'media'), false, 'médias rendus');

-- Effacer les messages d'un compte, sans les lire : propriétaire seul.
select pg_temp.as_user('b');
set local role authenticated;
select throws_ok($$ select public.console_clear_account_messages(pg_temp.uid('e'), 'Messages de spam') $$,
  'P0001', 'ADMIN_REQUIRED', 'modérateur : pas d''effacement');
select pg_temp.as_user('a');
select is(public.console_clear_account_messages(pg_temp.uid('e'), 'Messages de spam'), 3,
  'propriétaire : 3 messages d''Eli effacés');
reset role;
select is((select count(*)::int from public.messages where sender_id = pg_temp.uid('e') and kind <> 'system'), 0,
  'plus aucun message d''Eli');
select is((select count(*)::int from public.messages where sender_id = pg_temp.uid('f') and kind = 'text'), 1,
  'ceux de Fati restent');

-- ---------------------------------------------------------------------------
-- B. Groupes
-- ---------------------------------------------------------------------------
select pg_temp.as_user('b');
set local role authenticated;
select is(jsonb_array_length(public.console_group_members(pg_temp.v('g')::uuid)), 3, '3 membres');
select is((public.console_group_members(pg_temp.v('g')::uuid) -> 0 ->> 'role'), 'owner', 'propriétaire en tête');
select ok(not (public.console_group_members(pg_temp.v('g')::uuid)::text like '%2267%'), 'jamais de numéro');
select is((public.console_group_member(pg_temp.v('g')::uuid, pg_temp.uid('e'), 'admin', 'Aide la vendeuse')
           ->> 'admins')::int, 2, 'Eli nommée administratrice');
select throws_ok($$ select public.console_group_member(pg_temp.v('g')::uuid, pg_temp.uid('e'), 'owner', 'Reprise') $$,
  'P0001', 'ADMIN_REQUIRED', 'modérateur : pas de transfert de propriété');
select is((public.console_group_update(pg_temp.v('g')::uuid, 'Marché de nuit', 'Ventes', false, 'Titre trompeur')
           ->> 'title'), 'Marché de nuit', 'groupe renommé');
select is((public.console_group_settings(pg_temp.v('g')::uuid, 'admins', 'admins', 300, 'Trop de spam')
           ->> 'posting'), 'admins', 'seuls les admins écrivent');
reset role;
select is((select read_erase_seconds from public.conversations where id = pg_temp.v('g')::uuid), 300,
  'effacer après lecture : 5 min');
select is((select case when body like '{%' then body::jsonb ->> 'a' end from public.messages
            where conversation_id = pg_temp.v('g')::uuid and kind = 'system'
              and case when body like '{%' then body::jsonb ->> 'e' end = 'title'
            order by sent_at desc limit 1), 'Privio', 'événement signé Privio');
select is((select sender_id from public.messages
            where conversation_id = pg_temp.v('g')::uuid and kind = 'system'
              and case when body like '{%' then body::jsonb ->> 'e' end = 'title'
            order by sent_at desc limit 1), null, 'aucun membre comme auteur');

select pg_temp.as_user('a');
set local role authenticated;
select lives_ok($$ select public.console_group_member(pg_temp.v('g')::uuid, pg_temp.uid('e'), 'owner', 'Dani absent') $$,
  'propriétaire : transfert');
reset role;
select is(private.member_role(pg_temp.v('g')::uuid, pg_temp.uid('e')), 'owner', 'Eli propriétaire');
select is(private.member_role(pg_temp.v('g')::uuid, pg_temp.uid('d')), 'admin', 'Dani administrateur');

-- Retirer la propriétaire : le plus ancien administrateur prend la suite.
select pg_temp.as_user('b');
set local role authenticated;
select lives_ok($$ select public.console_group_member(pg_temp.v('g')::uuid, pg_temp.uid('e'), 'remove', 'Arnaque') $$,
  'membre retiré');
reset role;
select is(private.member_role(pg_temp.v('g')::uuid, pg_temp.uid('e')), null, 'Eli n''est plus membre');
select is(private.member_role(pg_temp.v('g')::uuid, pg_temp.uid('d')), 'owner', 'Dani reprend la propriété');

-- Vider les messages d'un groupe : propriétaire seul ; une trace signée Privio reste.
select pg_temp.as_user('b');
set local role authenticated;
select throws_ok($$ select public.console_clear_group_messages(pg_temp.v('g')::uuid, 'Contenu illicite') $$,
  'P0001', 'ADMIN_REQUIRED', 'modérateur : pas de vidage');
select pg_temp.as_user('a');
select ok(public.console_clear_group_messages(pg_temp.v('g')::uuid, 'Contenu illicite') > 0, 'groupe vidé');
reset role;
select is((select count(*)::int from public.messages where conversation_id = pg_temp.v('g')::uuid), 1,
  'seule la trace reste');
select is((select body::jsonb ->> 'e' from public.messages where conversation_id = pg_temp.v('g')::uuid),
  'cleared', 'trace « vidé »');

-- ---------------------------------------------------------------------------
-- A. Supprimer un compte : propriétaire seul, confirmation « SUPPRIMER »
-- ---------------------------------------------------------------------------
select pg_temp.as_user('b');
set local role authenticated;
select throws_ok($$ select public.console_delete_account(pg_temp.uid('f'), 'SUPPRIMER', 'Compte frauduleux') $$,
  'P0001', 'ADMIN_REQUIRED', 'modérateur : pas de suppression');
select pg_temp.as_user('a');
select throws_ok($$ select public.console_delete_account(pg_temp.uid('f'), 'oui', 'Compte frauduleux') $$,
  'P0001', 'CONFIRMATION_REQUIRED', 'confirmation exigée');
select throws_ok($$ select public.console_delete_account(pg_temp.uid('b'), 'SUPPRIMER', 'Essai interdit') $$,
  'P0001', 'ADMIN_PROTECTED', 'compte de l''équipe protégé');
select lives_ok($$ select public.console_delete_account(pg_temp.uid('f'), 'SUPPRIMER', 'Compte frauduleux') $$,
  'compte supprimé');
reset role;
select is((select count(*)::int from auth.users where id = pg_temp.uid('f')), 0, 'Fati n''existe plus');

-- Journal : chaque action, avec son motif, dans la bonne rubrique.
select is((select count(*)::int from private.admin_audit
            where action in ('profile_edit', 'restriction', 'messages_clear', 'group_member',
                             'group_update', 'group_settings', 'account_delete')), 12, 'tout est journalisé');
select is((select count(*)::int from private.admin_audit
            where action in ('profile_edit', 'restriction', 'messages_clear', 'group_member',
                             'group_update', 'group_settings', 'account_delete')
              and coalesce(detail ->> 'note', '') = ''), 0, 'toujours avec un motif');
select is(private.journal_type('account_delete'), 'accounts', 'rubrique comptes');
select is(private.journal_type('group_member'), 'groups', 'rubrique groupes');

select * from finish();
rollback;
