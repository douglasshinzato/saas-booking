-- Limita os agendamentos futuros por telefone na reserva pública.
-- A agenda criada pelo painel não tem limite. Só o corpo da função muda.
create or replace function public.create_public_booking(
  p_establishment_id uuid,
  p_professional_id uuid,
  p_service_ids uuid[],
  p_start_time timestamp,
  p_customer_name text,
  p_customer_phone text,
  p_customer_email text default null,
  p_notes text default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_name text := trim(coalesce(p_customer_name, ''));
  v_phone text := regexp_replace(coalesce(p_customer_phone, ''), '\D', '', 'g');
  v_total integer;
  v_found integer;
  v_end timestamp;
  v_day date := p_start_time::date;
  v_customer_id uuid;
  v_start timestamp := p_start_time;
  v_service record;
  -- Serviços futuros que um telefone pode ter por estabelecimento.
  c_max_future constant integer := 10;
  v_future integer;
begin
  if v_name = '' or length(v_name) > 255 then
    raise exception 'Informe seu nome';
  end if;
  if length(v_phone) <> 11 then
    raise exception 'Informe um celular com DDD (11 dígitos)';
  end if;
  if length(coalesce(p_customer_email, '')) > 255 or length(coalesce(p_notes, '')) > 1000 then
    raise exception 'Email ou observação muito longos';
  end if;
  if p_start_time is null or coalesce(cardinality(p_service_ids), 0) = 0 then
    raise exception 'Escolha os serviços e o horário';
  end if;

  if not exists (
    select 1 from public.professionals p
    where p.id = p_professional_id
      and p.establishment_id = p_establishment_id
      and p.is_active
  ) then
    raise exception 'Profissional indisponível';
  end if;

  -- Serviço repetido, inativo ou de outro estabelecimento faz a contagem divergir.
  select count(*), sum(s.duration_minutes) into v_found, v_total
  from public.services s
  where s.id = any (p_service_ids)
    and s.establishment_id = p_establishment_id
    and s.is_active;
  if v_found <> cardinality(p_service_ids) then
    raise exception 'Serviço indisponível';
  end if;

  -- start_time é a hora local do estabelecimento, sem fuso cadastrado. Usa o fuso
  -- mais atrasado do Brasil para nunca recusar um horário ainda válido; a página
  -- já esconde os horários passados.
  if p_start_time < now() at time zone 'America/Rio_Branco' then
    raise exception 'Este horário já passou';
  end if;

  v_end := p_start_time + v_total * interval '1 minute';
  if not exists (
    select 1 from public.schedules h
    where h.establishment_id = p_establishment_id
      and h.professional_id is null
      and h.day_of_week = extract(dow from v_day)
      and h.is_open
      and p_start_time >= v_day + h.open_time
      and v_end <= v_day + h.close_time
      and (
        h.break_start is null or h.break_end is null
        or v_end <= v_day + h.break_start
        or p_start_time >= v_day + h.break_end
      )
  ) then
    raise exception 'O estabelecimento não atende neste horário';
  end if;

  insert into public.customers (establishment_id, name, phone, email)
  values (p_establishment_id, v_name, v_phone, nullif(trim(p_customer_email), ''))
  on conflict (establishment_id, phone) do nothing;

  select c.id into v_customer_id
  from public.customers c
  where c.establishment_id = p_establishment_id and c.phone = v_phone
  for update; -- reservas simultâneas do mesmo telefone esperam a vez

  select count(*) into v_future
  from public.appointments a
  where a.customer_id = v_customer_id
    and a.status not in ('cancelled', 'completed')
    and a.start_time >= now() at time zone 'America/Rio_Branco';
  if v_future + cardinality(p_service_ids) > c_max_future then
    raise exception 'Este telefone atingiu o limite de agendamentos futuros. Entre em contato com o estabelecimento.';
  end if;

  for v_service in
    select s.id, s.duration_minutes
    from unnest(p_service_ids) with ordinality as x (id, ord)
    join public.services s on s.id = x.id
    order by x.ord
  loop
    insert into public.appointments (
      establishment_id, professional_id, service_id, customer_id,
      start_time, duration_minutes, status, notes
    ) values (
      p_establishment_id, p_professional_id, v_service.id, v_customer_id,
      v_start, v_service.duration_minutes, 'confirmed', nullif(trim(p_notes), '')
    );
    v_start := v_start + v_service.duration_minutes * interval '1 minute';
  end loop;
exception
  when exclusion_violation then
    raise exception 'Este horário acabou de ser reservado. Escolha outro.'
      using errcode = 'exclusion_violation';
end;
$$;
