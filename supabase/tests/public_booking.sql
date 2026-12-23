-- Testa a reserva pública e o isolamento entre estabelecimentos.
-- Uso: psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -f supabase/tests/public_booking.sql
-- Tudo roda em uma transação desfeita no final.
begin;

insert into auth.users (id, email, raw_user_meta_data) values
  ('00000000-0000-0000-0000-0000000000a1', 'a@example.com', '{"establishment_name":"A","slug":"teste-a","full_name":"Dono A"}'),
  ('00000000-0000-0000-0000-0000000000b1', 'b@example.com', '{"establishment_name":"B","slug":"teste-b","full_name":"Dono B"}');

create temp table ctx as
select
  (select id from public.establishments where slug = 'teste-a') as a,
  (select id from public.establishments where slug = 'teste-b') as b,
  '00000000-0000-0000-0000-0000000000d1'::uuid as pro,
  '00000000-0000-0000-0000-0000000000e1'::uuid as corte,
  '00000000-0000-0000-0000-0000000000e2'::uuid as barba,
  '00000000-0000-0000-0000-0000000000e3'::uuid as servico_b,
  (current_date + 30)::timestamp as dia;
grant select on ctx to anon, authenticated;

insert into public.professionals (id, establishment_id, name) select pro, a, 'Ana' from ctx;
insert into public.services (id, establishment_id, name, duration_minutes, price)
  select corte, a, 'Corte', 30, 50 from ctx union all
  select barba, a, 'Barba', 30, 30 from ctx union all
  select servico_b, b, 'Outro', 30, 10 from ctx;
insert into public.schedules (establishment_id, day_of_week, is_open, open_time, close_time, break_start, break_end)
  select a, d, true, '09:00', '18:00', '12:00', '13:00' from ctx, generate_series(0, 6) d;

-- Executa um comando e confere o erro esperado.
create function pg_temp.expect_error(cmd text, expected text) returns void language plpgsql as $$
begin
  begin
    execute cmd;
  exception when others then
    if sqlerrm not like '%' || expected || '%' then
      raise exception 'erro inesperado em [%]: %', cmd, sqlerrm;
    end if;
    return;
  end;
  raise exception 'deveria falhar: %', cmd;
end $$;
create function pg_temp.book(hora interval, servicos uuid[] default null, fone text default '(65) 99999-0001') returns void language sql as $$
  select public.create_public_booking(a, pro, coalesce(servicos, array[corte]), dia + hora, 'Cliente', fone) from ctx;
$$;

-- Visitante sem login
set local role anon;
do $$
begin
  assert (select count(*) from public.schedules s, ctx where s.establishment_id = ctx.a) = 7, 'horários devem ser públicos';
  perform pg_temp.book('09:00', (select array[corte, barba] from ctx));
  assert (select count(*) from ctx, public.get_busy_slots(ctx.a)) = 2, 'dois serviços ocupam dois horários';
  assert (select count(*) from public.customers) = 0, 'visitante não lê clientes';
  assert (select count(*) from public.appointments) = 0, 'visitante não lê agendamentos';

  perform pg_temp.expect_error($c$select pg_temp.book('09:00')$c$, 'acabou de ser reservado');
  perform pg_temp.expect_error($c$select pg_temp.book('09:15')$c$, 'acabou de ser reservado');
  -- O primeiro serviço caberia às 10:00, mas o segundo colide: nada pode ser gravado.
  perform pg_temp.book('10:30');
  perform pg_temp.expect_error($c$select pg_temp.book('10:00', (select array[corte, barba] from ctx))$c$, 'acabou de ser reservado');
  assert (select count(*) from ctx, public.get_busy_slots(ctx.a)) = 3, 'falha não deixa reserva pela metade';

  perform pg_temp.expect_error($c$select pg_temp.book('08:30')$c$, 'não atende');
  perform pg_temp.expect_error($c$select pg_temp.book('17:45')$c$, 'não atende');
  perform pg_temp.expect_error($c$select pg_temp.book('11:45')$c$, 'não atende');
  perform pg_temp.expect_error($c$select pg_temp.book('-40 days')$c$, 'já passou');
  perform pg_temp.expect_error($c$select pg_temp.book('14:00', (select array[servico_b] from ctx))$c$, 'Serviço indisponível');
  perform pg_temp.expect_error($c$select pg_temp.book('14:00', null, '123')$c$, 'celular com DDD');
  perform pg_temp.expect_error($c$insert into public.customers (establishment_id, name, phone) select a, 'X', '65999990009' from ctx$c$, 'row-level security');
  perform pg_temp.expect_error($c$insert into public.appointments (establishment_id, start_time, duration_minutes) select a, dia, 30 from ctx$c$, 'row-level security');
end $$;
reset role;

do $$
begin
  assert (select count(*) from public.customers c, ctx where c.establishment_id = ctx.a) = 1, 'mesmo telefone reutiliza o cliente';
end $$;

-- Dono do estabelecimento B
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000b1","role":"authenticated"}';
do $$
begin
  assert (select count(*) from public.customers) = 0, 'dono de B não vê clientes de A';
  perform pg_temp.expect_error($c$update public.profiles set establishment_id = (select a from ctx) where id = auth.uid()$c$, 'permission denied');
  perform pg_temp.expect_error($c$insert into public.customers (establishment_id, name, phone) select a, 'X', '65999990009' from ctx$c$, 'row-level security');
end $$;

-- Dono do estabelecimento A
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a1","role":"authenticated"}';
do $$
begin
  assert (select count(*) from public.appointments) = 3, 'dono vê a própria agenda';
  perform pg_temp.expect_error($c$insert into public.appointments (establishment_id, professional_id, start_time, duration_minutes) select a, pro, dia + interval '9 hours', 30 from ctx$c$, 'appointments_no_overlap');
  update public.appointments set status = 'cancelled' where start_time = (select dia + interval '10 hours 30 minutes' from ctx);
end $$;
reset role;

-- Horário cancelado volta a ficar livre
set local role anon;
do $$ begin perform pg_temp.book('10:30', null, '65999990002'); end $$;
reset role;

-- Limite de 10 serviços futuros por telefone
set local role anon;
do $$
begin
  for i in 1..5 loop
    perform pg_temp.book(make_interval(days => i, hours => 14), (select array[corte, barba] from ctx), '65999990003');
  end loop;
  perform pg_temp.expect_error($c$select pg_temp.book('6 days 14 hours', null, '65999990003')$c$, 'limite de agendamentos');
  -- Outro telefone não é afetado
  perform pg_temp.book('6 days 14 hours', null, '65999990004');
end $$;
reset role;

-- Cancelar libera espaço no limite
update public.appointments set status = 'cancelled'
where id = (select a.id from public.appointments a join public.customers c on c.id = a.customer_id
            where c.phone = '65999990003' limit 1);
set local role anon;
do $$ begin perform pg_temp.book('7 days 14 hours', null, '65999990003'); end $$;
reset role;

rollback;
\echo 'OK: reserva pública'
