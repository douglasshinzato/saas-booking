-- Schema existente no Supabase antes das migrations, exportado em 23/12/2026.
-- O projeto remoto já contém estes objetos: não execute este arquivo nele.

create table public.establishments (
  id uuid not null default gen_random_uuid(),
  name character varying(255) not null,
  slug character varying(255) not null,
  phone character varying(11),
  address text,
  logo_url text,
  primary_color character varying(7) default '#000000',
  created_at timestamp with time zone default now(),
  updated_at timestamp with time zone default now(),
  constraint establishments_pkey primary key (id),
  constraint establishments_slug_key unique (slug),
  constraint check_establishments_phone_format check (phone is null or (length(phone::text) = 11 and phone::text ~ '^\d+$'))
);

create table public.profiles (
  id uuid not null,
  establishment_id uuid,
  full_name character varying(255) not null,
  email character varying(255) not null,
  role character varying(20) default 'admin',
  created_at timestamp with time zone default now(),
  updated_at timestamp with time zone default now(),
  constraint profiles_pkey primary key (id),
  constraint profiles_id_fkey foreign key (id) references auth.users (id) on delete cascade,
  constraint profiles_establishment_id_fkey foreign key (establishment_id) references public.establishments (id) on delete cascade
);

create table public.professionals (
  id uuid not null default gen_random_uuid(),
  establishment_id uuid,
  name character varying(255) not null,
  phone character varying(11),
  is_active boolean default true,
  created_at timestamp with time zone default now(),
  updated_at timestamp with time zone default now(),
  constraint professionals_pkey primary key (id),
  constraint professionals_establishment_id_fkey foreign key (establishment_id) references public.establishments (id) on delete cascade,
  constraint check_professionals_phone_format check (phone is null or (length(phone::text) = 11 and phone::text ~ '^\d+$'))
);

create table public.services (
  id uuid not null default gen_random_uuid(),
  establishment_id uuid,
  name character varying(255) not null,
  duration_minutes integer not null,
  price numeric(10, 2) not null,
  is_active boolean default true,
  created_at timestamp with time zone default now(),
  updated_at timestamp with time zone default now(),
  description text,
  category character varying(50) default 'Hair',
  constraint services_pkey primary key (id),
  constraint services_establishment_id_fkey foreign key (establishment_id) references public.establishments (id) on delete cascade
);

create table public.customers (
  id uuid not null default gen_random_uuid(),
  establishment_id uuid,
  name character varying(255) not null,
  phone character varying(11) not null,
  email character varying(255),
  created_at timestamp with time zone default now(),
  updated_at timestamp with time zone default now(),
  constraint customers_pkey primary key (id),
  constraint customers_establishment_id_phone_key unique (establishment_id, phone),
  constraint customers_establishment_id_fkey foreign key (establishment_id) references public.establishments (id) on delete cascade,
  constraint check_customers_phone_format check (length(phone::text) = 11 and phone::text ~ '^\d+$')
);

create table public.appointments (
  id uuid not null default gen_random_uuid(),
  establishment_id uuid,
  professional_id uuid,
  service_id uuid,
  customer_id uuid,
  start_time timestamp without time zone not null,
  duration_minutes integer not null,
  status character varying(20) default 'confirmed',
  notes text,
  created_at timestamp with time zone default now(),
  updated_at timestamp with time zone default now(),
  constraint appointments_pkey primary key (id),
  constraint appointments_establishment_id_fkey foreign key (establishment_id) references public.establishments (id) on delete cascade,
  constraint appointments_professional_id_fkey foreign key (professional_id) references public.professionals (id) on delete set null,
  constraint appointments_service_id_fkey foreign key (service_id) references public.services (id) on delete set null,
  constraint appointments_customer_id_fkey foreign key (customer_id) references public.customers (id) on delete cascade
);

create table public.blocked_periods (
  id uuid not null default gen_random_uuid(),
  professional_id uuid,
  start_time timestamp with time zone not null,
  end_time timestamp with time zone not null,
  reason character varying(255),
  created_at timestamp with time zone default now(),
  constraint blocked_periods_pkey primary key (id),
  constraint blocked_periods_professional_id_fkey foreign key (professional_id) references public.professionals (id) on delete cascade
);

create table public.schedules (
  id uuid not null default gen_random_uuid(),
  establishment_id uuid,
  professional_id uuid,
  day_of_week integer not null,
  is_open boolean default true,
  open_time time without time zone not null,
  close_time time without time zone not null,
  break_start time without time zone,
  break_end time without time zone,
  created_at timestamp with time zone default now(),
  updated_at timestamp with time zone default now(),
  constraint schedules_pkey primary key (id),
  constraint schedules_unique_day unique (establishment_id, professional_id, day_of_week),
  constraint schedules_establishment_id_fkey foreign key (establishment_id) references public.establishments (id) on delete cascade,
  constraint schedules_professional_id_fkey foreign key (professional_id) references public.professionals (id) on delete cascade,
  constraint schedules_day_of_week_check check (day_of_week >= 0 and day_of_week <= 6)
);

create index schedules_establishment_id_idx on public.schedules using btree (establishment_id);
create index schedules_professional_id_idx on public.schedules using btree (professional_id);
create index schedules_day_of_week_idx on public.schedules using btree (day_of_week);
create index idx_services_establishment on public.services using btree (establishment_id);
create index idx_services_category on public.services using btree (category);
create index idx_professionals_establishment on public.professionals using btree (establishment_id);
create index idx_professionals_phone on public.professionals using btree (phone);
create index idx_appointments_establishment on public.appointments using btree (establishment_id);
create index idx_appointments_professional on public.appointments using btree (professional_id);
create index idx_appointments_customer on public.appointments using btree (customer_id);
create index idx_appointments_service on public.appointments using btree (service_id);
create index idx_appointments_status on public.appointments using btree (status);
create index idx_appointments_start_time on public.appointments using btree (start_time);
create index idx_blocked_periods_professional on public.blocked_periods using btree (professional_id);
create index idx_establishments_slug on public.establishments using btree (slug);
create index idx_establishments_phone on public.establishments using btree (phone);
create index idx_customers_establishment on public.customers using btree (establishment_id);
create index idx_customers_phone on public.customers using btree (phone);
create index idx_profiles_establishment on public.profiles using btree (establishment_id);

create function public.get_my_establishment_id()
returns uuid
language sql
stable security definer
set search_path to 'public'
as $function$
  SELECT establishment_id FROM public.profiles WHERE id = auth.uid() LIMIT 1;
$function$;

create function public.update_updated_at_column()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
BEGIN
  NEW.updated_at = NOW();
  RETURN NEW;
END;
$function$;

create function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
DECLARE
  new_establishment_id uuid;
BEGIN
  -- 1. Cria Estabelecimento
  INSERT INTO public.establishments (name, slug)
  VALUES (
    new.raw_user_meta_data->>'establishment_name',
    new.raw_user_meta_data->>'slug'
  )
  RETURNING id INTO new_establishment_id;

  -- 2. Cria Profile (Com a correção do Email)
  INSERT INTO public.profiles (id, establishment_id, full_name, email, role)
  VALUES (
    new.id,
    new_establishment_id,
    new.raw_user_meta_data->>'full_name',
    new.email, -- ✅ Correção: Salvando o email corretamente
    'admin'
  );

  RETURN new;
END;
$function$;

create function public.check_appointment_conflict()
returns trigger
language plpgsql
as $function$
BEGIN
  -- Valida conflitos de horário no nível do banco
  IF EXISTS (
    SELECT 1 FROM appointments
    WHERE professional_id = NEW.professional_id
      AND status != 'cancelled'
      AND id != COALESCE(NEW.id, '00000000-0000-0000-0000-000000000000'::uuid)
      AND (
        -- Novo agendamento começa durante um existente
        (NEW.start_time >= start_time 
         AND NEW.start_time < start_time + (duration_minutes || ' minutes')::interval)
        OR
        -- Novo agendamento termina durante um existente
        (NEW.start_time + (NEW.duration_minutes || ' minutes')::interval > start_time 
         AND NEW.start_time + (NEW.duration_minutes || ' minutes')::interval <= start_time + (duration_minutes || ' minutes')::interval)
        OR
        -- Novo agendamento engloba um existente
        (NEW.start_time <= start_time 
         AND NEW.start_time + (NEW.duration_minutes || ' minutes')::interval >= start_time + (duration_minutes || ' minutes')::interval)
      )
  ) THEN
    RAISE EXCEPTION 'Conflito de horário: já existe um agendamento para este profissional neste horário';
  END IF;
  
  RETURN NEW;
END;
$function$;

create function public.clean_old_cancelled_appointments()
returns void
language plpgsql
as $function$
BEGIN
  DELETE FROM appointments
  WHERE status = 'cancelled'
    AND start_time < NOW() - INTERVAL '30 days';
END;
$function$;

create trigger update_establishments_modtime before update on public.establishments
  for each row execute function public.update_updated_at_column();
create trigger update_profiles_modtime before update on public.profiles
  for each row execute function public.update_updated_at_column();
create trigger update_professionals_modtime before update on public.professionals
  for each row execute function public.update_updated_at_column();
create trigger update_services_modtime before update on public.services
  for each row execute function public.update_updated_at_column();
create trigger update_customers_modtime before update on public.customers
  for each row execute function public.update_updated_at_column();
create trigger update_appointments_modtime before update on public.appointments
  for each row execute function public.update_updated_at_column();
create trigger prevent_appointment_conflict before insert or update on public.appointments
  for each row execute function public.check_appointment_conflict();
create trigger on_auth_user_created after insert on auth.users
  for each row execute function public.handle_new_user();

alter table public.establishments enable row level security;
alter table public.profiles enable row level security;
alter table public.professionals enable row level security;
alter table public.services enable row level security;
alter table public.customers enable row level security;
alter table public.appointments enable row level security;
alter table public.blocked_periods enable row level security;
alter table public.schedules enable row level security;

create policy establishments_select on public.establishments for select
  using (true);
create policy establishments_update on public.establishments for update
  using (id = public.get_my_establishment_id());
create policy profiles_select on public.profiles for select
  using (id = auth.uid() or establishment_id = public.get_my_establishment_id());
create policy profiles_insert on public.profiles for insert
  with check (id = (select auth.uid()));
create policy profiles_update on public.profiles for update
  using (id = (select auth.uid()));
create policy professionals_select on public.professionals for select
  using (is_active = true or establishment_id = public.get_my_establishment_id());
create policy professionals_insert on public.professionals for insert
  with check (establishment_id = public.get_my_establishment_id());
create policy professionals_update on public.professionals for update
  using (establishment_id = public.get_my_establishment_id());
create policy professionals_delete on public.professionals for delete
  using (establishment_id = public.get_my_establishment_id());
create policy services_select on public.services for select
  using (is_active = true or establishment_id = public.get_my_establishment_id());
create policy services_insert on public.services for insert
  with check (establishment_id = public.get_my_establishment_id());
create policy services_update on public.services for update
  using (establishment_id = public.get_my_establishment_id());
create policy services_delete on public.services for delete
  using (establishment_id = public.get_my_establishment_id());
create policy customers_select on public.customers for select
  using (establishment_id = public.get_my_establishment_id());
create policy customers_insert on public.customers for insert
  with check (true);
create policy customers_update on public.customers for update
  using (establishment_id = public.get_my_establishment_id());
create policy customers_delete on public.customers for delete
  using (establishment_id = public.get_my_establishment_id());
create policy appointments_select on public.appointments for select
  using (establishment_id = public.get_my_establishment_id());
create policy appointments_insert on public.appointments for insert
  with check (true);
create policy appointments_update on public.appointments for update
  using (establishment_id = public.get_my_establishment_id());
create policy appointments_delete on public.appointments for delete
  using (establishment_id = public.get_my_establishment_id());
create policy blocked_periods_all on public.blocked_periods for all
  using (professional_id in (
    select professionals.id from public.professionals
    where professionals.establishment_id = public.get_my_establishment_id()
  ));
create policy "Users can view schedules of their establishment" on public.schedules for select
  using (establishment_id in (select profiles.establishment_id from public.profiles where profiles.id = auth.uid()));
create policy "Users can insert schedules for their establishment" on public.schedules for insert
  with check (establishment_id in (select profiles.establishment_id from public.profiles where profiles.id = auth.uid()));
create policy "Users can update schedules of their establishment" on public.schedules for update
  using (establishment_id in (select profiles.establishment_id from public.profiles where profiles.id = auth.uid()));
create policy "Users can delete schedules of their establishment" on public.schedules for delete
  using (establishment_id in (select profiles.establishment_id from public.profiles where profiles.id = auth.uid()));

grant all on all tables in schema public to anon, authenticated, service_role;
