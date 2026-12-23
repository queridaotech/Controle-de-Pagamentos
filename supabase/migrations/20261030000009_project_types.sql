-- =============================================================================
-- Tipos de projeto cadastráveis (somente administradores alteram)
-- Antes: lista fixa em CHECK. Agora: tabela project_types.
-- =============================================================================
create table if not exists public.project_types (
  id          uuid primary key default gen_random_uuid(),
  name        text not null check (length(btrim(name)) between 1 and 80),
  active      boolean not null default true,
  sort_order  integer not null default 0,
  created_at  timestamptz not null default now()
);
create unique index if not exists project_types_name_key on public.project_types (lower(btrim(name)));

insert into public.project_types (name, sort_order) values
  ('CRC Petrobras', 1), ('Consultoria CRC', 2), ('Assessoria CRC', 3),
  ('Treinamento', 4), ('Cadastros Corporativos', 5), ('Suporte Pontual', 6)
on conflict do nothing;

-- Remove a lista fixa de tipos da tabela de projetos
alter table public.projects drop constraint if exists projects_project_type_check;

alter table public.project_types enable row level security;
drop policy if exists project_types_select on public.project_types;
drop policy if exists project_types_write on public.project_types;
create policy project_types_select on public.project_types for select to authenticated
  using (public.is_active_user());
create policy project_types_write on public.project_types for all to authenticated
  using (public.is_admin()) with check (public.is_admin());
revoke all on public.project_types from anon;
grant select, insert, update, delete on public.project_types to authenticated;

-- Todo projeto precisa usar um tipo cadastrado (ao criar ou ao trocar o tipo)
create or replace function public.validate_project_type()
returns trigger language plpgsql as $$
begin
  if tg_op = 'INSERT' or new.project_type is distinct from old.project_type then
    if not exists (select 1 from public.project_types where name = new.project_type) then
      raise exception 'Tipo de projeto não cadastrado: %', new.project_type;
    end if;
  end if;
  return new;
end $$;
drop trigger if exists trg_projects_validate_type on public.projects;
create trigger trg_projects_validate_type before insert or update of project_type on public.projects
  for each row execute function public.validate_project_type();

-- Não permite excluir um tipo que já está em uso por projetos
create or replace function public.guard_project_type_delete()
returns trigger language plpgsql as $$
begin
  if exists (select 1 from public.projects where project_type = old.name) then
    raise exception 'Há projetos usando o tipo "%". Desative-o em vez de excluir.', old.name;
  end if;
  return old;
end $$;
drop trigger if exists trg_project_types_guard_delete on public.project_types;
create trigger trg_project_types_guard_delete before delete on public.project_types
  for each row execute function public.guard_project_type_delete();

-- Renomear um tipo atualiza também os projetos que o utilizam (de forma atômica)
create or replace function public.rename_project_type(p_id uuid, p_name text)
returns void language plpgsql as $$
declare v_old text; v_new text := btrim(p_name);
begin
  if not public.is_admin() then
    raise exception 'Apenas administradores podem alterar tipos de projeto';
  end if;
  if v_new is null or v_new = '' then
    raise exception 'Informe o nome do tipo de projeto';
  end if;
  select name into v_old from public.project_types where id = p_id;
  if v_old is null then raise exception 'Tipo de projeto não encontrado'; end if;
  if v_old = v_new then return; end if;
  update public.project_types set name = v_new where id = p_id;
  update public.projects set project_type = v_new where project_type = v_old;
end $$;
grant execute on function public.rename_project_type(uuid, text) to authenticated;
