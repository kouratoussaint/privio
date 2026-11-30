-- Lot 7.6 — Documents PDF : quota journalier (5) atomique et remboursable, taille annoncée
-- contrôlée, validation réservée au service, nom du document, lecture réservée aux membres,
-- réglages et exceptions de la console.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();
insert into private.policies (key, value) values ('connection_requests_required', 'false');
update private.runtime_settings set value = '+22670000001' where key = 'admin_phone_e164';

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
  select (public.get_document_quota() ->> 'used')::int $$;
grant execute on function pg_temp.v(text), pg_temp.as_user(char), pg_temp.used()
  to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Infrastructure et réglages
-- ---------------------------------------------------------------------------
select ok(to_regclass('storage.buckets') is null
          or (select count(*) = 1 from storage.buckets
               where id = 'documents' and not public and allowed_mime_types = array['application/pdf']),
  'compartiment « documents » privé, PDF uniquement');
select ok(to_regclass('storage.objects') is null
          or (select bool_and(cmd = 'SELECT') and count(*) = 2 from pg_policies
               where schemaname = 'storage'
                 and policyname in ('privio_document_read', 'privio_document_evidence_read')),
  'Storage : lecture seule des documents, aucune écriture cliente');
select results_eq(
  $$ select category, admin_locked, implemented, private.policy_value(key)
       from private.policy_definitions where key = 'document_upload_enabled' $$,
  $$ values ('features'::text, false, true, 'true'::jsonb) $$,
  'console : « Documents » est un interrupteur ordinaire, activé (décision F1)');
select results_eq(
  $$ select key, category from private.policy_definitions
      where key in ('document_daily_limit', 'document_max_bytes', 'video_daily_limit',
                    'video_max_seconds', 'video_max_bytes') order by key $$,
  $$ values ('document_daily_limit'::text, 'media'::text), ('document_max_bytes', 'media'),
            ('video_daily_limit', 'media'), ('video_max_bytes', 'media'), ('video_max_seconds', 'media') $$,
  'console, rubrique « Médias » : nombre et taille des documents et des vidéos');
select pg_temp.as_user('a');
select results_eq(
  $$ select (public.get_client_policies() -> 'values' ->> k)::int from unnest(array['document_daily_limit', 'document_max_bytes']) k $$,
  $$ values (5), (10485760) $$,
  'téléphones : 5 documents par jour, 10 Mio');

-- ---------------------------------------------------------------------------
-- Quota : 5 par jour, débit atomique, idempotent ; taille annoncée contrôlée d'abord
-- ---------------------------------------------------------------------------
set local role authenticated;
insert into t values ('conv', public.start_direct_conversation('00000000-0000-0000-0000-0000000000b1')::text);
select is((public.get_document_quota() ->> 'limit')::int, 5, 'quota par défaut : 5 documents par jour');
select throws_ok(format($$ select * from public.prepare_document_message(%L, gen_random_uuid(), 11000000) $$,
  pg_temp.v('conv')), 'P0001', 'MEDIA_TOO_LARGE', 'document annoncé de plus de 10 Mio : refusé');
select is(pg_temp.used(), 0, 'document trop lourd : rien n''est débité');

insert into t values ('cid1', gen_random_uuid()::text);
insert into t select 'path1', path
  from public.prepare_document_message(pg_temp.v('conv')::uuid, pg_temp.v('cid1')::uuid, 250000);
select matches(pg_temp.v('path1'), '^' || pg_temp.v('conv') || '/[0-9a-f-]{36}\.pdf$',
  'chemin opaque rangé sous la discussion');
select is(pg_temp.used(), 1, 'une réservation = un document débité');
select is((select path from public.prepare_document_message(pg_temp.v('conv')::uuid, pg_temp.v('cid1')::uuid, 250000)),
  pg_temp.v('path1'), 'renvoi : même réservation');
select is(pg_temp.used(), 1, 'renvoi : jamais débité deux fois');
select is(public.document_upload_target(pg_temp.v('cid1')::uuid), pg_temp.v('path1'),
  'morceaux : la réservation est retrouvée');
do $$ begin
  for i in 2..5 loop
    insert into t select 'path' || i, path
      from public.prepare_document_message(pg_temp.v('conv')::uuid, gen_random_uuid(), 1000);
  end loop;
end $$;
select throws_ok(format($$ select * from public.prepare_document_message(%L, gen_random_uuid(), 1000) $$,
  pg_temp.v('conv')), 'P0001', 'DOCUMENT_QUOTA_REACHED', '6e document du jour : refusé');
select is((public.get_video_quota() ->> 'used')::int, 0, 'les vidéos ont leur propre quota');

select pg_temp.as_user('c');
select throws_ok(format($$ select public.document_upload_target(%L) $$, pg_temp.v('cid1')),
  'P0001', 'MEDIA_NOT_FOUND', 'impossible d''écrire dans la réservation d''un autre');

-- ---------------------------------------------------------------------------
-- Fonctions réservées au service ; refus remboursés
-- ---------------------------------------------------------------------------
select pg_temp.as_user('a');
select throws_ok(format($$ select public.commit_document_upload(%L, 1000) $$, pg_temp.v('path1')),
  '42501', null, 'l''application ne peut pas valider un document elle-même');
select throws_ok($$ select public.document_limits() $$, '42501', null, 'limites internes : service seulement');
reset role;
set local role service_role;
select throws_ok(format($$ select public.commit_document_upload(%L, 11000000) $$, pg_temp.v('path1')),
  'P0001', 'MEDIA_TOO_LARGE', 'document réel de plus de 10 Mio : refusé');
select lives_ok(format($$ select public.commit_document_upload(%L, 250000) $$, pg_temp.v('path1')),
  'document de 250 Ko : validé');
select lives_ok(format($$ select public.release_media_reservation(%L) $$, pg_temp.v('path2')),
  'fichier refusé : réservation libérée');
select pg_temp.as_user('a');
set local role authenticated;
select is(pg_temp.used(), 4, 'échec AVANT envoi : document remboursé');

-- ---------------------------------------------------------------------------
-- Publication : nom du document, lecture, règles du message
-- ---------------------------------------------------------------------------
select throws_ok(format($$ select * from public.send_document_message(%L, %L, '   ') $$,
  pg_temp.v('conv'), pg_temp.v('cid1')), 'P0001', 'BODY_INVALID', 'nom vide : refusé');
select throws_ok(format($$ select * from public.send_document_message(%L, %L, repeat('x', 121)) $$,
  pg_temp.v('conv'), pg_temp.v('cid1')), 'P0001', 'BODY_INVALID', 'nom de plus de 120 caractères : refusé');
select throws_ok(format($$ select * from public.send_document_message(%L, %L, E'Facture\n.pdf') $$,
  pg_temp.v('conv'), pg_temp.v('cid1')), 'P0001', 'BODY_INVALID', 'caractère de contrôle : refusé');
insert into t select 'd1', id::text
  from public.send_document_message(pg_temp.v('conv')::uuid, pg_temp.v('cid1')::uuid, '  Facture novembre.pdf ');
select results_eq(
  format($$ select body, media_bytes from public.send_document_message(%L, %L) $$, pg_temp.v('conv'), pg_temp.v('cid1')),
  $$ values ('Facture novembre.pdf'::text, 250000) $$, 'renvoi : même message, nom et taille');
select throws_ok(format($$ select public.edit_message(%L, 'autre.pdf') $$, pg_temp.v('d1')),
  'P0001', 'MESSAGE_NOT_EDITABLE', 'un document ne se renomme pas');

select pg_temp.as_user('b');
select results_eq(
  format($$ select kind, body, media_path, media_bytes, media_width, media_duration_ms
              from public.get_messages(%L) $$, pg_temp.v('conv')),
  format($$ values ('document'::text, 'Facture novembre.pdf'::text, %L::text, 250000, null::integer, null::integer) $$,
    pg_temp.v('path1')),
  'le destinataire voit le document : nom et taille');
select ok(private.can_read_document(pg_temp.v('path1')), 'le destinataire peut télécharger le document');
select is((select unread_count from public.list_conversations() where conversation_id = pg_temp.v('conv')::uuid),
  1, 'un document compte comme non lu');
select is((select kind from public.list_conversation_media(pg_temp.v('conv')::uuid)), 'document',
  'médias de la discussion : le document y figure');
insert into t select 'r1', id::text
  from public.send_message(pg_temp.v('conv')::uuid, gen_random_uuid(), 'Reçu', pg_temp.v('d1')::uuid);
select results_eq(
  format($$ select reply_kind, reply_preview from public.get_messages(%L) where id = %L $$, pg_temp.v('conv'), pg_temp.v('r1')),
  $$ values ('document'::text, 'Facture novembre.pdf'::text) $$, 'une réponse cite un document (son nom)');
select lives_ok(format($$ select public.report('spam', %L, %L, %L, null, true) $$,
  '00000000-0000-0000-0000-0000000000a1', pg_temp.v('conv'), pg_temp.v('d1')), 'un document peut être signalé');

select pg_temp.as_user('c');
select ok(not private.can_read_document(pg_temp.v('path1')), 'une personne extérieure ne peut pas télécharger');

select pg_temp.as_user('a');
set local role authenticated;
select lives_ok(format($$ select public.delete_message_for_everyone(%L) $$, pg_temp.v('d1')),
  'l''expéditeur supprime le document pour tous');
select pg_temp.as_user('b');
select ok(not private.can_read_document(pg_temp.v('path1')), 'document supprimé : plus téléchargeable');

-- ---------------------------------------------------------------------------
-- Console : exceptions par compte et par groupe, interrupteur
-- ---------------------------------------------------------------------------
select pg_temp.as_user('a');
select lives_ok(format($$ select public.console_set_override('user', %L, 'document_daily_limit', '12', null, null) $$,
  '00000000-0000-0000-0000-0000000000b1'), 'exception : 12 documents par jour pour Bob');
insert into t values ('g', public.create_group('Marché', null, array['00000000-0000-0000-0000-0000000000b1'::uuid])::text);
select lives_ok(format($$ select public.console_set_override('group', %L, 'document_upload_enabled', 'false', null, null) $$,
  pg_temp.v('g')), 'exception : pas de documents dans ce groupe');
reset role;
update private.document_quota_daily set used = 0;
select pg_temp.as_user('a');
set local role authenticated;
select throws_ok(format($$ select * from public.prepare_document_message(%L, gen_random_uuid(), 1000) $$,
  pg_temp.v('g')), 'P0001', 'FEATURE_DISABLED', 'groupe sans documents : envoi refusé');
select pg_temp.as_user('b');
select is((public.get_document_quota() ->> 'limit')::int, 12, 'Bob : 12 documents par jour');
reset role;
insert into private.policies (key, value) values ('document_upload_enabled', 'false');
select pg_temp.as_user('a');
set local role authenticated;
select throws_ok(format($$ select * from public.prepare_document_message(%L, gen_random_uuid(), 1000) $$,
  pg_temp.v('conv')), 'P0001', 'FEATURE_DISABLED', 'documents coupés dans la console : envoi refusé');

select * from finish();
rollback;
