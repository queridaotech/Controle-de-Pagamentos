-- =============================================================================
-- Responsável pelo projeto + visibilidade por usuário
--   Administrador: vê e gerencia todos os projetos; escolhe o responsável.
--   Colaborador:   vê somente os projetos em que é responsável (criados por ele
--                  ou atribuídos por um administrador). Vale para parcelas,
--                  pagamentos, notas fiscais, dashboard, agenda e relatórios.
-- =============================================================================
alter table public.projects
  add column if not exists owner_id uuid references auth.users (id) on delete set null;
create index if not exists idx_projects_owner on public.projects (owner_id);

-- Projetos existentes ficam com quem os criou
update public.projects set owner_id = created_by where owner_id is null;

-- Acesso ao projeto: administrador ou responsável (usuário ativo)
create or replace function public.can_access_project(p_project_id uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select public.is_active_user() and (
    public.is_admin()
    or exists (select 1 from public.projects where id = p_project_id and owner_id = auth.uid())
  )
$$;

-- Mesmo teste para o caminho de um arquivo do Storage ("<id do projeto>/arquivo.pdf")
create or replace function public.can_access_project_path(p_name text)
returns boolean language plpgsql stable security definer set search_path = public as $$
begin
  return public.can_access_project(split_part(p_name, '/', 1)::uuid);
exception when others then
  return false;
end $$;
grant execute on function public.can_access_project(uuid), public.can_access_project_path(text) to authenticated;

-- Regras do responsável: colaborador sempre cria em seu próprio nome e não reatribui
create or replace function public.enforce_project_owner()
returns trigger language plpgsql as $$
begin
  if tg_op = 'INSERT' then
    if public.is_admin() then
      new.owner_id := coalesce(new.owner_id, auth.uid());
    else
      new.owner_id := auth.uid();
    end if;
  elsif new.owner_id is distinct from old.owner_id and not public.is_admin() then
    raise exception 'Apenas administradores podem alterar o responsável pelo projeto';
  end if;
  if new.owner_id is not null and (tg_op = 'INSERT' or new.owner_id is distinct from old.owner_id) then
    if not exists (select 1 from public.profiles where id = new.owner_id and active) then
      raise exception 'O responsável precisa ser um usuário ativo';
    end if;
  end if;
  return new;
end $$;
drop trigger if exists trg_projects_owner on public.projects;
create trigger trg_projects_owner before insert or update of owner_id on public.projects
  for each row execute function public.enforce_project_owner();

-- RLS: projetos, parcelas e pagamentos só para administrador ou responsável
drop policy if exists projects_all on public.projects;
create policy projects_all on public.projects for all to authenticated
  using (public.is_active_user() and (public.is_admin() or owner_id = auth.uid()))
  with check (public.is_active_user() and (public.is_admin() or owner_id = auth.uid()));

drop policy if exists installments_all on public.installments;
create policy installments_all on public.installments for all to authenticated
  using (public.can_access_project(project_id)) with check (public.can_access_project(project_id));

drop policy if exists payments_all on public.payments;
create policy payments_all on public.payments for all to authenticated
  using (exists (select 1 from public.installments i where i.id = installment_id))
  with check (exists (select 1 from public.installments i where i.id = installment_id));

-- Histórico: administrador vê tudo; colaborador vê apenas o que ele mesmo fez
drop policy if exists audit_log_select on public.audit_log;
create policy audit_log_select on public.audit_log for select to authenticated
  using (public.is_admin() or (public.is_active_user() and changed_by = auth.uid()));

-- Notas fiscais (Storage): só quem tem acesso ao projeto
drop policy if exists invoices_select on storage.objects;
drop policy if exists invoices_insert on storage.objects;
drop policy if exists invoices_update on storage.objects;
drop policy if exists invoices_delete on storage.objects;
create policy invoices_select on storage.objects for select to authenticated
  using (bucket_id = 'invoices' and public.can_access_project_path(name));
create policy invoices_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'invoices' and public.can_access_project_path(name));
create policy invoices_update on storage.objects for update to authenticated
  using (bucket_id = 'invoices' and public.can_access_project_path(name))
  with check (bucket_id = 'invoices' and public.can_access_project_path(name));
create policy invoices_delete on storage.objects for delete to authenticated
  using (bucket_id = 'invoices' and public.can_access_project_path(name));

-- View de projetos com o responsável (colunas novas no final)
create or replace view public.projects_view
with (security_invoker = true) as
select
  p.id,
  p.client_id,
  c.name  as client_name,
  c.cnpj  as cnpj,
  p.project_type,
  p.start_date,
  p.first_due_date,
  p.total_value,
  p.status,
  p.notes,
  p.payment_condition_id,
  pc.name as payment_condition_name,
  p.created_at,
  coalesce(sum(iv.paid_amount), 0)::numeric(14, 2)                                  as total_received,
  coalesce(sum(iv.balance), 0)::numeric(14, 2)                                      as total_pending,
  coalesce(sum(iv.balance) filter (where iv.is_overdue), 0)::numeric(14, 2)         as total_overdue,
  count(iv.id) filter (where iv.status <> 'cancelado')                              as installments_count,
  count(iv.id) filter (where iv.status = 'pago')                                    as installments_paid,
  (coalesce(sum(iv.amount) filter (where iv.status <> 'cancelado'), 0) - p.total_value)::numeric(14, 2) as schedule_diff,
  p.invoice_number,
  p.invoice_file_path,
  p.invoice_file_name,
  p.owner_id,
  coalesce(nullif(btrim(ow.full_name), ''), ow.email)                               as owner_name
from public.projects p
join public.clients c on c.id = p.client_id
left join public.payment_conditions pc on pc.id = p.payment_condition_id
left join public.installments_view iv on iv.project_id = p.id
left join public.profiles ow on ow.id = p.owner_id
group by p.id, c.name, c.cnpj, pc.name, ow.full_name, ow.email;
