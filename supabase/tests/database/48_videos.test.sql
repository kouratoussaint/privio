-- Lot 7.5 — Vidéos : quota journalier (2) atomique et remboursable, contrôle de la taille
-- annoncée, validation réservée au service (durée, dimensions, taille), lecture réservée aux
-- membres, réglage « Vidéos » de la console.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();
insert into private.policies (key, value) values ('connection_requests_required', 'false');

insert into auth.users (id, phone, phone_confirmed_at) values
  ('00000000-0000-0000-0000-0000000000a1', '22670000001', now()),
  ('00000000-0000-0000-0000-0000000000b1', '22670000002', now()),
  ('00000000-0000-0000-0000-0000000000c1', '22670000003', now());
insert into auth.sessions (id, user_id) values
  ('00000000-0000-0000-0000-00000000aaaa', '00000000-0000-0000-0000-0000000000a1'),
  ('00000000-0000-0000-0000-00000000bbbb', '00000000-0000-0000-0000-0000000000b1'),
  ('00000000-0000-0000-0000-00000000cccc', '00000000-0000-0000-0000-0000000000c1');
insert into public.profiles (id, handle, display_name) values
  ('00000000-0000-0000-0000-0000000000a1', 'alice_bf', 'Alice'),
  ('00000000-0000-0000-0000-0000000000b1', 'bob_ouaga', 'Bob'),
  ('00000000-0000-0000-0000-0000000000c1', 'carla', 'Carla');

create temporary table t (k text primary key, v text) on commit drop;
grant all on t to authenticated, service_role;
create function pg_temp.as_user(p char) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object(
    'sub', '00000000-0000-0000-0000-0000000000' || p || '1',
    'session_id', '00000000-0000-0000-0000-00000000' || repeat(p, 4),
    'role', 'authenticated')::text, true);
$$;
create function pg_temp.v(p_k text) returns text language sql as $$ select v from t where k = p_k $$;
create function pg_temp.used() returns int language sql as $$
  select (public.get_video_quota() ->> 'used')::int $$;
grant execute on function pg_temp.v(text), pg_temp.as_user(char), pg_temp.used()
  to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Infrastructure et réglages
-- ---------------------------------------------------------------------------
select ok(to_regclass('storage.buckets') is null
          or (select count(*) = 2 from storage.buckets
               where id in ('videos', 'video-parts') and not public),
  'compartiments « videos » et « video-parts » privés');
select ok(to_regclass('storage.objects') is null
          or (select bool_and(cmd = 'SELECT') and count(*) = 2 from pg_policies
               where schemaname = 'storage'
                 and policyname in ('privio_video_read', 'privio_video_evidence_read')),
  'Storage : lecture seule des vidéos, aucune écriture cliente');
select ok(to_regclass('storage.objects') is null
          or not exists (select 1 from pg_policies where schemaname = 'storage'
                          and coalesce(qual, '') || coalesce(with_check, '') like '%video-parts%'),
  'morceaux en cours d''envoi : aucune lecture par les téléphones');
select results_eq(
  $$ select category, admin_locked, implemented, private.policy_value(key)
       from private.policy_definitions where key = 'video_upload_enabled' $$,
  $$ values ('features'::text, false, true, 'true'::jsonb) $$,
  'console : « Vidéos » est un interrupteur ordinaire, activé (décision F1)');
select pg_temp.as_user('a');
select results_eq(
  $$ select (public.get_client_policies() -> 'values' ->> k)::int from unnest(array['video_daily_limit', 'video_max_seconds', 'video_max_bytes']) k $$,
  $$ values (2), (60), (16777216) $$,
  'téléphones : 2 vidéos par jour, 60 s, 16 Mio');

-- ---------------------------------------------------------------------------
-- Quota : 2 par jour, débit atomique, idempotent ; taille annoncée contrôlée d'abord
-- ---------------------------------------------------------------------------
select pg_temp.as_user('a');
set local role authenticated;
insert into t values ('conv', public.start_direct_conversation('00000000-0000-0000-0000-0000000000b1')::text);
select is((public.get_video_quota() ->> 'limit')::int, 2, 'quota par défaut : 2 vidéos par jour');

select throws_ok(format($$ select * from public.prepare_video_message(%L, gen_random_uuid(), 17000000) $$,
  pg_temp.v('conv')), 'P0001', 'MEDIA_TOO_LARGE', 'vidéo annoncée de plus de 16 Mio : refusée');
select is(pg_temp.used(), 0, 'vidéo trop lourde : rien n''est débité');

insert into t values ('cid1', gen_random_uuid()::text);
insert into t select 'path1', path
  from public.prepare_video_message(pg_temp.v('conv')::uuid, pg_temp.v('cid1')::uuid, 5000000);
select matches(pg_temp.v('path1'), '^' || pg_temp.v('conv') || '/[0-9a-f-]{36}\.mp4$',
  'chemin opaque rangé sous la discussion');
select is(pg_temp.used(), 1, 'une réservation = une vidéo débitée');
select is((select path from public.prepare_video_message(pg_temp.v('conv')::uuid, pg_temp.v('cid1')::uuid, 5000000)),
  pg_temp.v('path1'), 'renvoi avec le même identifiant client : même réservation');
select is(pg_temp.used(), 1, 'renvoi : jamais débité deux fois');
select is(public.video_upload_target(pg_temp.v('cid1')::uuid), pg_temp.v('path1'),
  'morceaux : la réservation est retrouvée par son identifiant client');
insert into t select 'path2', path
  from public.prepare_video_message(pg_temp.v('conv')::uuid, gen_random_uuid(), 3000000);
select is((public.get_video_quota() ->> 'remaining')::int, 0, 'compteur : plus aucune vidéo aujourd''hui');
select throws_ok(format($$ select * from public.prepare_video_message(%L, gen_random_uuid(), 1000) $$,
  pg_temp.v('conv')), 'P0001', 'VIDEO_QUOTA_REACHED', '3e vidéo du jour : refusée');
select is(pg_temp.used(), 2, 'refus : rien n''est débité ni réservé');
select is((public.get_photo_quota() ->> 'used')::int, 0, 'les photos ont leur propre quota (décision E1)');

select pg_temp.as_user('c');
select throws_ok(format($$ select public.video_upload_target(%L) $$, pg_temp.v('cid1')),
  'P0001', 'MEDIA_NOT_FOUND', 'morceaux : impossible d''écrire dans la réservation d''un autre');
select throws_ok(format($$ select * from public.prepare_video_message(%L, gen_random_uuid(), 1000) $$,
  pg_temp.v('conv')), 'P0001', 'NOT_MEMBER', 'une personne extérieure ne peut rien réserver');

-- ---------------------------------------------------------------------------
-- Fonctions réservées au service
-- ---------------------------------------------------------------------------
select pg_temp.as_user('a');
select throws_ok(format($$ select public.commit_video_upload(%L, 10000, 854, 480, 1000) $$, pg_temp.v('path1')),
  '42501', null, 'l''application ne peut pas valider une vidéo elle-même');
select throws_ok($$ select public.video_limits() $$, '42501', null, 'limites internes : service seulement');

reset role;
set local role service_role;
select is(public.video_limits() ->> 'max_dimension', '1280', 'plus grand côté : 1280 px');
select throws_ok(format($$ select public.commit_video_upload(%L, 62000, 854, 480, 1000) $$, pg_temp.v('path1')),
  'P0001', 'VIDEO_TOO_LONG', 'vidéo de 62 s : refusée');
select throws_ok(format($$ select public.commit_video_upload(%L, 30000, 1920, 1080, 1000) $$, pg_temp.v('path1')),
  'P0001', 'MEDIA_INVALID', 'vidéo de 1920 px : refusée');
select throws_ok(format($$ select public.commit_video_upload(%L, 30000, 854, 480, 17000000) $$, pg_temp.v('path1')),
  'P0001', 'MEDIA_TOO_LARGE', 'vidéo réelle de plus de 16 Mio : refusée');
select lives_ok(format($$ select public.commit_video_upload(%L, 60800, 480, 854, 6500000) $$, pg_temp.v('path1')),
  'vidéo de 60,8 s en 480 × 854, 6,5 Mo : validée');

-- Fichier refusé par la fonction : réservation abandonnée, vidéo remboursée.
select lives_ok(format($$ select public.release_media_reservation(%L) $$, pg_temp.v('path2')),
  'fichier refusé : réservation libérée');
reset role;
select is((select state from private.media_objects where path = pg_temp.v('path2')), 'purge',
  'réservation libérée : à effacer');
select pg_temp.as_user('a');
set local role authenticated;
select is(pg_temp.used(), 1, 'échec AVANT envoi : vidéo remboursée');
select throws_ok(format($$ select public.video_upload_target(%L) $$, pg_temp.v('cid1')),
  'P0001', 'MEDIA_NOT_FOUND', 'vidéo validée : plus aucun morceau accepté');

-- ---------------------------------------------------------------------------
-- Publication, lecture, règles du message
-- ---------------------------------------------------------------------------
select throws_ok(format($$ select * from public.send_video_message(%L, %L, repeat('x', 1001)) $$,
  pg_temp.v('conv'), pg_temp.v('cid1')), 'P0001', 'BODY_INVALID', 'légende de plus de 1000 caractères : refusée');
insert into t select 'v1', id::text
  from public.send_video_message(pg_temp.v('conv')::uuid, pg_temp.v('cid1')::uuid, '  La fête  ');
select is((select body from public.messages where id = pg_temp.v('v1')::uuid), 'La fête', 'légende enregistrée');
select results_eq(
  format($$ select id::text, media_duration_ms, media_bytes from public.send_video_message(%L, %L) $$,
    pg_temp.v('conv'), pg_temp.v('cid1')),
  format($$ values (%L::text, 60800, 6500000) $$, pg_temp.v('v1')), 'renvoi : même message, durée et taille');
select throws_ok(format($$ select public.edit_message(%L, 'autre') $$, pg_temp.v('v1')),
  'P0001', 'MESSAGE_NOT_EDITABLE', 'une vidéo ne se modifie pas');
select throws_ok(format($$ select * from public.send_video_message(%L, %L) $$, pg_temp.v('conv'), gen_random_uuid()),
  'P0001', 'MEDIA_NOT_FOUND', 'aucune publication sans fichier validé');

select pg_temp.as_user('b');
select results_eq(
  format($$ select kind, body, media_path, media_duration_ms, media_width, media_height, media_bytes
              from public.get_messages(%L) $$, pg_temp.v('conv')),
  format($$ values ('video'::text, 'La fête'::text, %L::text, 60800, 480, 854, 6500000) $$, pg_temp.v('path1')),
  'le destinataire voit la vidéo : légende, durée, dimensions et taille');
select ok(private.can_read_video(pg_temp.v('path1')), 'le destinataire peut télécharger la vidéo');
select ok(private.can_read_video(pg_temp.v('path1') || '.jpg'), '… et son aperçu');
select ok(not private.can_read_video(pg_temp.v('path1') || '.txt'), 'aucun autre fichier à côté');
select is((select unread_count from public.list_conversations() where conversation_id = pg_temp.v('conv')::uuid),
  1, 'une vidéo compte comme non lue');
select is((select last_kind from public.list_conversations() where conversation_id = pg_temp.v('conv')::uuid),
  'video', 'liste des discussions : dernier message « vidéo »');
select is((select kind from public.list_conversation_media(pg_temp.v('conv')::uuid)), 'video',
  'médias de la discussion : la vidéo y figure');
insert into t select 'r1', id::text
  from public.send_message(pg_temp.v('conv')::uuid, gen_random_uuid(), 'Super !', pg_temp.v('v1')::uuid);
select results_eq(
  format($$ select reply_kind, reply_preview from public.get_messages(%L) where id = %L $$, pg_temp.v('conv'), pg_temp.v('r1')),
  $$ values ('video'::text, 'La fête'::text) $$, 'une réponse cite une vidéo (type et légende)');

select pg_temp.as_user('c');
select ok(not private.can_read_video(pg_temp.v('path1')), 'une personne extérieure ne peut pas télécharger');
select ok(not private.can_read_video(pg_temp.v('path1') || '.jpg'), '… ni l''aperçu');

-- Signalement avec copie : vidéo conservée pour la modération.
select pg_temp.as_user('b');
select lives_ok(format($$ select public.report('inappropriate', %L, %L, %L, null, true) $$,
  '00000000-0000-0000-0000-0000000000a1', pg_temp.v('conv'), pg_temp.v('v1')), 'une vidéo peut être signalée');
reset role;
select ok((select report_hold_until > now() from private.media_objects where path = pg_temp.v('path1')),
  'vidéo signalée conservée pour la modération');
select is((select metric from private.daily_stats where metric = 'messages_video'), 'messages_video',
  'statistiques : les vidéos sont comptées');

-- Suppression pour tous : illisible aussitôt, PAS de remboursement.
select pg_temp.as_user('a');
set local role authenticated;
select lives_ok(format($$ select public.delete_message_for_everyone(%L) $$, pg_temp.v('v1')),
  'l''expéditeur supprime la vidéo pour tous');
select is(pg_temp.used(), 1, 'suppression APRÈS envoi : pas de remboursement');
select pg_temp.as_user('b');
select ok(not private.can_read_video(pg_temp.v('path1')), 'vidéo supprimée : plus téléchargeable');
select results_eq(
  format($$ select media_path, media_duration_ms, media_bytes from public.get_messages(%L) where id = %L $$,
    pg_temp.v('conv'), pg_temp.v('v1')),
  $$ values (null::text, null::integer, null::integer) $$, 'vidéo supprimée : plus de chemin, de durée ni de taille');

-- Réservation restée en plan plus d'une heure : abandonnée et remboursée.
select pg_temp.as_user('a');
set local role authenticated;
insert into t select 'path3', path
  from public.prepare_video_message(pg_temp.v('conv')::uuid, gen_random_uuid(), 2000000);
select is(pg_temp.used(), 2, 'nouvelle réservation débitée');
reset role;
update private.media_objects set created_at = now() - interval '2 hours' where path = pg_temp.v('path3');
select private.purge_expired();
select is((select state from private.media_objects where path = pg_temp.v('path3')), 'purge',
  'réservation abandonnée : à effacer');
select pg_temp.as_user('a');
set local role authenticated;
select is(pg_temp.used(), 1, 'réservation abandonnée : remboursée');

-- ---------------------------------------------------------------------------
-- Console : « Vidéos » coupées, puis quota à 0
-- ---------------------------------------------------------------------------
reset role;
insert into private.policies (key, value) values ('video_upload_enabled', 'false');
select pg_temp.as_user('a');
set local role authenticated;
select throws_ok(format($$ select * from public.prepare_video_message(%L, gen_random_uuid(), 1000) $$,
  pg_temp.v('conv')), 'P0001', 'FEATURE_DISABLED', 'vidéos coupées dans la console : envoi refusé');
reset role;
update private.policies set value = 'true' where key = 'video_upload_enabled';
insert into private.policies (key, value) values ('video_daily_limit', '0');
select pg_temp.as_user('a');
set local role authenticated;
select throws_ok(format($$ select * from public.prepare_video_message(%L, gen_random_uuid(), 1000) $$,
  pg_temp.v('conv')), 'P0001', 'VIDEO_QUOTA_REACHED', 'quota à 0 : aucune vidéo');

-- ---------------------------------------------------------------------------
-- Lot 7.5-bis : réglages de la console (taille dans « Médias », exceptions)
-- ---------------------------------------------------------------------------
reset role;
-- Alice devient propriétaire de la console (comme dans 46_console_pilotage).
update private.runtime_settings set value = '+22670000001' where key = 'admin_phone_e164';
update private.policies set value = '2' where key = 'video_daily_limit';
update private.video_quota_daily set used = 0;
select results_eq(
  $$ select category, advanced from private.policy_definitions where key = 'video_max_bytes' $$,
  $$ values ('media'::text, false) $$,
  'taille maximale d''une vidéo : dans « Médias », plus dans « Avancé »');
select pg_temp.as_user('a');
set local role authenticated;
select lives_ok(format($$ select public.console_set_override('user', %L, 'video_daily_limit', '5', 7, 'Reportage') $$,
  '00000000-0000-0000-0000-0000000000b1'), 'exception : 5 vidéos par jour pour Bob, 7 jours');
select throws_ok(format($$ select public.console_set_override('user', %L, 'video_daily_limit', '11', null, null) $$,
  '00000000-0000-0000-0000-0000000000b1'), 'P0001', 'POLICY_OUT_OF_BOUNDS', 'exception : 10 au plus');
select is((public.get_video_quota() ->> 'limit')::int, 2, 'Alice : toujours 2 par jour');
insert into t values ('g', public.create_group('Marché', null, array['00000000-0000-0000-0000-0000000000b1'::uuid])::text);
select lives_ok(format($$ select public.console_set_override('group', %L, 'video_upload_enabled', 'false', null, null) $$,
  pg_temp.v('g')), 'exception : pas de vidéos dans ce groupe');
select throws_ok(format($$ select * from public.prepare_video_message(%L, gen_random_uuid(), 1000) $$,
  pg_temp.v('g')), 'P0001', 'FEATURE_DISABLED', 'groupe sans vidéos : envoi refusé');
select lives_ok(format($$ select * from public.prepare_video_message(%L, gen_random_uuid(), 1000) $$,
  pg_temp.v('conv')), 'à deux : vidéo toujours possible');
select pg_temp.as_user('b');
select is((public.get_video_quota() ->> 'limit')::int, 5, 'Bob : 5 vidéos par jour');
select is((public.get_client_policies() -> 'values' ->> 'video_daily_limit')::int, 5,
  'son application connaît sa limite');

select * from finish();
rollback;
