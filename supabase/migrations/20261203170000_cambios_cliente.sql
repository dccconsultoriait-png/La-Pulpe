-- El cliente puede corregir el texto de una pieza lista o pedir que la IA la rehaga (máx. 2 veces).
-- Un cambio no descuenta cupo y se reprocesa aunque la semana esté llena.
alter table public.reels add column if not exists cambios int not null default 0;
alter table public.reels add column if not exists primer_inicio timestamptz;

create or replace function public.piezas_usadas(p_business_id uuid, p_total boolean default false)
 returns integer language sql stable security definer set search_path to 'public'
as $function$
  select coalesce(sum(piezas), 0)::int from reels
  where business_id = p_business_id
    and status in ('en_proceso', 'listo', 'cambio_pedido', 'publicado')
    and (p_total or coalesce(primer_inicio, started_at) >= inicio_semana());
$function$;

do $$
declare d text;
begin
  foreach d in array array['public.tomar_siguiente_video', 'public.tomar_siguiente_foto'] loop
    d := pg_get_functiondef(d::regproc);
    if position('r.cambios > 0' in d) = 0 then
      d := replace(d, 'and (p.videos_por_semana is null or', 'and (r.cambios > 0 or p.videos_por_semana is null or');
      d := replace(d, 'and (p.videos_total is null or', 'and (r.cambios > 0 or p.videos_total is null or');
      execute d;
    end if;
  end loop;
  d := pg_get_functiondef('public.pagina_cliente'::regproc);
  if position('''cambios''' in d) = 0 then
    d := replace(d, '''cantidad'', coalesce(jsonb_array_length(r.archivos), 1))',
                    '''cantidad'', coalesce(jsonb_array_length(r.archivos), 1), ''cambios'', r.cambios, ''pedido_cambio'', r.change_request)');
    execute d;
  end if;
end $$;

create or replace function public.editar_texto(p_token uuid, p_reel_id uuid, p_caption text, p_hashtags text)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare b businesses%rowtype; r reels%rowtype;
begin
  select * into b from businesses where token_subida = p_token;
  if not found then return jsonb_build_object('ok', false, 'error', 'Este link no es válido.'); end if;
  select * into r from reels where id = p_reel_id and business_id = b.id;
  if not found then return jsonb_build_object('ok', false, 'error', 'No encontramos esa pieza.'); end if;
  if r.status not in ('listo', 'publicado') then
    return jsonb_build_object('ok', false, 'error', 'Esta pieza todavía no está lista.');
  end if;
  if coalesce(trim(p_caption), '') = '' then
    return jsonb_build_object('ok', false, 'error', 'El texto no puede quedar vacío.');
  end if;
  update reels set
    caption = left(trim(p_caption), 2200),
    hashtags = coalesce((select array_agg(x) from regexp_split_to_table(left(trim(coalesce(p_hashtags, '')), 500), '\s+') x where x <> ''), '{}'),
    updated_at = now()
  where id = r.id;
  insert into eventos (business_id, tipo, detalle)
  values (b.id, 'texto_editado', jsonb_build_object('reel_id', r.id, 'antes', r.caption));
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.pedir_cambio(p_token uuid, p_reel_id uuid, p_pedido text)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare b businesses%rowtype; r reels%rowtype; v_pedido text := left(trim(coalesce(p_pedido, '')), 600);
begin
  select * into b from businesses where token_subida = p_token;
  if not found then return jsonb_build_object('ok', false, 'error', 'Este link no es válido.'); end if;
  select * into r from reels where id = p_reel_id and business_id = b.id for update;
  if not found then return jsonb_build_object('ok', false, 'error', 'No encontramos esa pieza.'); end if;
  if r.status not in ('listo', 'publicado') then
    return jsonb_build_object('ok', false, 'error', 'Esta pieza ya se está procesando.');
  end if;
  if r.cambios >= 2 then
    return jsonb_build_object('ok', false, 'error', 'Ya pediste 2 cambios para esta pieza. Escribinos y lo vemos juntos.');
  end if;
  if v_pedido = '' then
    return jsonb_build_object('ok', false, 'error', 'Contanos qué querés cambiar.');
  end if;
  update reels set
    change_request = v_pedido,
    client_note = trim(coalesce(client_note, '') || E'\n\nPEDIDO DE CAMBIO DEL CLIENTE (tenelo en cuenta al escribir los textos): ' || v_pedido),
    cambios = cambios + 1,
    primer_inicio = coalesce(primer_inicio, started_at),
    status = 'crudo', intentos = 0, error_message = null, updated_at = now()
  where id = r.id;
  insert into eventos (business_id, tipo, detalle)
  values (b.id, 'cambio_pedido', jsonb_build_object('reel_id', r.id, 'pedido', v_pedido, 'numero', r.cambios + 1));
  return jsonb_build_object('ok', true, 'quedan', 1 - r.cambios);
end $$;

revoke all on function public.editar_texto(uuid, uuid, text, text) from public;
revoke all on function public.pedir_cambio(uuid, uuid, text) from public;
grant execute on function public.editar_texto(uuid, uuid, text, text) to anon, authenticated, service_role;
grant execute on function public.pedir_cambio(uuid, uuid, text) to anon, authenticated, service_role;
