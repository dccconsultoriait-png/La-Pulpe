-- Link personal de cada cliente a la app, guardado en su fila (se arma solo)
alter table public.businesses add column if not exists link_app text;

create or replace function public.set_link_app()
returns trigger language plpgsql security definer set search_path to 'public' as $$
begin
  new.link_app := rtrim(coalesce((select valor from configuracion where clave = 'url_pagina'), ''), '/')
                  || '/?t=' || new.token_subida::text;
  return new;
end $$;
revoke all on function public.set_link_app() from public, anon, authenticated;

drop trigger if exists trg_link_app on public.businesses;
create trigger trg_link_app before insert or update of token_subida on public.businesses
for each row execute function public.set_link_app();

update public.businesses
set link_app = rtrim(coalesce((select valor from configuracion where clave = 'url_pagina'), ''), '/') || '/?t=' || token_subida::text;
