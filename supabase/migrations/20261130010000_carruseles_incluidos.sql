-- Carruseles incluidos por plan: el Pro trae 2 carruseles por semana que no descuentan piezas.
-- Se cuentan por la semana en que se suben (lunes a domingo, hora de Argentina).

alter table planes add column if not exists carruseles_por_semana int not null default 0;
alter table reels add column if not exists carrusel_incluido boolean not null default false;

update planes set carruseles_por_semana = 2 where id = 'pro';

-- Los carruseles gratis del Pro que ya se subieron esta semana cuentan como incluidos.
update reels r set carrusel_incluido = true
  from businesses b
 where b.id = r.business_id and b.plan_id = 'pro' and r.tipo = 'carrusel' and r.piezas = 0
   and r.created_at >= inicio_semana()
   and not exists (select 1 from eventos e where e.tipo = 'regalo_usado' and e.detalle->>'pedido_id' = r.id::text);

create or replace function carruseles_incluidos_usados(p_business_id uuid, p_excepto uuid default null)
returns int language sql stable security definer set search_path = public as $$
  select count(*)::int from reels
   where business_id = p_business_id and tipo = 'carrusel' and carrusel_incluido
     and created_at >= inicio_semana() and status not in ('error', 'descartado')
     and (p_excepto is null or id <> p_excepto);
$$;
revoke all on function carruseles_incluidos_usados(uuid, uuid) from public, anon, authenticated;

create or replace function public.confirmar_subida(p_token uuid, p_pedido_id uuid, p_archivos jsonb)
 returns jsonb language plpgsql security definer set search_path to 'public'
as $function$
declare
  b businesses%rowtype; r reels%rowtype;
  v_lista jsonb; v_faltan int; v_piezas int; v_regalos jsonb; v_idx int; v_incluido boolean := false;
  v_incluidos int;
begin
  select * into b from businesses where token_subida = p_token;
  if not found then return jsonb_build_object('ok', false, 'error', 'Este link no es válido.'); end if;
  select * into r from reels where id = p_pedido_id and business_id = b.id for update;
  if not found then return jsonb_build_object('ok', false, 'error', 'No encontré esa subida.'); end if;
  if r.status <> 'subiendo' then return jsonb_build_object('ok', true, 'estado', r.status); end if;

  select jsonb_agg(a || jsonb_build_object('file_id', coalesce(
            (select e->>'file_id' from jsonb_array_elements(p_archivos) e where e->>'nombre' = a->>'nombre' limit 1),
            a->>'file_id')) order by ord)
    into v_lista
    from jsonb_array_elements(r.archivos) with ordinality as t(a, ord);
  select count(*) into v_faltan from jsonb_array_elements(v_lista) a where coalesce(a->>'file_id', '') = '';
  if v_faltan > 0 then
    update reels set archivos = v_lista, updated_at = now() where id = r.id;
    return jsonb_build_object('ok', false, 'error', 'Faltan archivos por subir.');
  end if;

  v_piezas := r.piezas;
  if r.tipo = 'carrusel' then
    v_regalos := coalesce(b.ajustes->'regalos_pendientes', '[]'::jsonb);
    select ord - 1 into v_idx from jsonb_array_elements(v_regalos) with ordinality as t(g, ord)
     where g->>'tipo' = 'carrusel' limit 1;
    select coalesce(carruseles_por_semana, 0) into v_incluidos from planes where id = b.plan_id;
    if v_idx is not null then
      v_piezas := 0;
      update businesses set ajustes = jsonb_set(ajustes, '{regalos_pendientes}', (v_regalos - v_idx)), updated_at = now()
       where id = b.id;
      insert into eventos (business_id, tipo, detalle)
      values (b.id, 'regalo_usado', jsonb_build_object('tipo', 'carrusel', 'pedido_id', r.id));
    elsif coalesce(v_incluidos, 0) > 0 and carruseles_incluidos_usados(b.id, r.id) < v_incluidos then
      v_piezas := 0;
      v_incluido := true;
    end if;
  end if;

  update reels
     set archivos = v_lista, raw_file_id = v_lista->0->>'file_id', piezas = v_piezas,
         carrusel_incluido = v_incluido, status = 'crudo', updated_at = now()
   where id = r.id;
  return jsonb_build_object('ok', true, 'estado', 'crudo');
end $function$;

create or replace function public.planes_publicos()
 returns jsonb language sql stable security definer set search_path to 'public'
as $function$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', id, 'nombre', nombre, 'precio', precio_ars, 'por_semana', videos_por_semana,
    'total', videos_total, 'dias', dias_duracion, 'carruseles', carruseles_por_semana) order by orden), '[]'::jsonb)
  from planes where publico;
$function$;

create or replace function public.pagina_cliente(p_token uuid)
 returns jsonb language plpgsql stable security definer set search_path to 'public'
as $function$
declare
  b businesses%rowtype;
  p planes%rowtype;
  v_limite int; v_usadas int; v_pendientes int;
  v_inc int; v_inc_usados int;
begin
  select * into b from businesses where token_subida = p_token;
  if not found then
    return jsonb_build_object('ok', false, 'error', 'Este link no es válido. Pedile uno nuevo a Multiredes.');
  end if;
  select * into p from planes where id = b.plan_id;

  v_limite := coalesce(p.videos_por_semana, p.videos_total);
  v_usadas := piezas_usadas(b.id, p.videos_por_semana is null and p.videos_total is not null);
  select coalesce(sum(piezas), 0)::int into v_pendientes from reels
   where business_id = b.id and status = 'crudo';
  v_inc := coalesce(p.carruseles_por_semana, 0);
  v_inc_usados := case when v_inc > 0 then carruseles_incluidos_usados(b.id) else 0 end;

  return jsonb_build_object(
    'ok', true,
    'nombre', b.name,
    'servicio', coalesce((select valor from configuracion where clave = 'nombre_servicio'), 'Multiredes'),
    'activo', b.estado in ('activo', 'en_gracia'),
    'estado', b.estado,
    'plan', coalesce(p.nombre, 'Sin plan'),
    'cupo', jsonb_build_object(
      'limite', v_limite,
      'semanal', p.videos_por_semana is not null,
      'usadas', v_usadas,
      'en_fila', v_pendientes,
      'quedan', case when v_limite is null then null else greatest(v_limite - v_usadas - v_pendientes, 0) end,
      'carruseles_incluidos', v_inc,
      'carruseles_quedan', greatest(v_inc - v_inc_usados, 0)),
    'regalos', coalesce(b.ajustes->'regalos_pendientes', '[]'::jsonb),
    'max_video_mb', coalesce((b.ajustes->>'tamano_max_mb')::int, 500),
    'pedidos', coalesce((
      select jsonb_agg(x order by x->>'creado' desc) from (
        select jsonb_build_object(
          'id', r.id, 'tipo', r.tipo, 'estado', r.status, 'creado', r.created_at, 'listo_en', r.ready_at,
          'nota', r.client_note, 'titulo', r.title, 'caption', r.caption,
          'hashtags', array_to_string(r.hashtags, ' '),
          'reel', r.ready_file_id, 'historia', r.historia_file_id, 'portada', r.portada_file_id,
          'salidas', coalesce(r.salidas, '[]'::jsonb),
          'cantidad', coalesce(jsonb_array_length(r.archivos), 1)) as x
        from reels r
        where r.business_id = b.id and r.status <> 'descartado'
          and (r.status <> 'subiendo' or r.created_at > now() - interval '1 hour')
        order by r.created_at desc limit 30) t), '[]'::jsonb)
  );
end $function$;

-- La Prueba, una sola vez por cliente.
create or replace function public.registrar_alta(p_email text, p_plan text, p_datos jsonb, p_logo_b64 text, p_logo_mime text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_email text := lower(trim(coalesce(p_email, '')));
  v_nombre text := left(trim(coalesce(p_datos->>'nombre', '')), 80);
  p planes%rowtype;
  b businesses%rowtype;
  v_slug text; v_base text; v_i int := 1;
  v_datos jsonb; v_tel text; v_ig text;
begin
  if v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then return jsonb_build_object('ok', false, 'error', 'Revisá el email.'); end if;
  if length(v_nombre) < 2 then return jsonb_build_object('ok', false, 'error', 'Falta el nombre del negocio.'); end if;
  if coalesce(trim(p_datos->>'rubro'), '') = '' then return jsonb_build_object('ok', false, 'error', 'Falta a qué se dedica el negocio.'); end if;
  if coalesce(length(p_logo_b64), 0) < 100 then return jsonb_build_object('ok', false, 'error', 'Falta el logo.'); end if;
  if length(p_logo_b64) > 4000000 then return jsonb_build_object('ok', false, 'error', 'El logo es muy pesado.'); end if;
  select * into p from planes where id = p_plan and publico;
  if not found then return jsonb_build_object('ok', false, 'error', 'Elegí un plan.'); end if;

  -- la Prueba se puede usar una sola vez por cliente (mismo email o mismo Instagram)
  if p.id = 'prueba' and exists (
    select 1 from businesses x
     where (lower(x.email) = v_email
            or (coalesce(trim(p_datos->>'instagram'), '') <> ''
                and lower(ltrim(x.datos->>'instagram', '@')) = lower(ltrim(trim(p_datos->>'instagram'), '@'))))
       and (x.carpeta_raiz_id is not null
            or exists (select 1 from eventos e where e.business_id = x.id and e.tipo = 'pago_aprobado'))) then
    return jsonb_build_object('ok', false, 'error', 'La Prueba se puede usar una sola vez. Elegí un plan mensual para seguir.');
  end if;

  -- ¿ya existe con ese email?
  select * into b from businesses where lower(email) = v_email order by created_at desc limit 1;
  if found and b.estado in ('activo', 'en_gracia') then
    return jsonb_build_object('ok', false, 'error', 'Ya tenés una cuenta activa con ese email. Revisá el mail de bienvenida o escribinos.');
  end if;

  v_tel := left(trim(coalesce(p_datos->>'telefono', '')), 40);
  v_ig := left(trim(coalesce(p_datos->>'instagram', '')), 60);
  if v_ig <> '' and left(v_ig, 1) <> '@' then v_ig := '@' || v_ig; end if;
  v_datos := jsonb_strip_nulls(jsonb_build_object(
    'nombre', v_nombre,
    'rubro', left(trim(p_datos->>'rubro'), 200),
    'descripcion', nullif(left(trim(coalesce(p_datos->>'descripcion', '')), 400), ''),
    'tono', coalesce(nullif(left(trim(coalesce(p_datos->>'tono', '')), 200), ''), 'cercano y simple, español rioplatense'),
    'telefono_reservas', nullif(v_tel, ''),
    'instagram', nullif(v_ig, ''),
    'direccion', nullif(left(trim(coalesce(p_datos->>'direccion', '')), 120), ''),
    'horario', nullif(left(trim(coalesce(p_datos->>'horario', '')), 120), ''),
    'hashtags_base', jsonb_build_array('#' || regexp_replace(v_nombre, '[^[:alnum:]]', '', 'g')),
    'color_marco', '#F3EBDD', 'color_texto', '#1A1A1A',
    'logo_en_reel', true, 'logo_ancho_px', 200, 'logo_opacidad', 0.9));

  if b.id is not null and b.estado in ('pendiente_pago', 'pausado', 'baja') and b.carpeta_raiz_id is null then
    -- reintento de un alta que no llegó a pagar: se actualiza la misma fila
    update businesses set name = v_nombre, plan_id = p.id, datos = v_datos, estado = 'pendiente_pago',
           mp_preapproval_id = null, mp_estado = null, updated_at = now()
     where id = b.id returning * into b;
  elsif b.id is not null and b.carpeta_raiz_id is not null then
    -- ex cliente que vuelve: conserva sus carpetas; el pago lo reactiva
    update businesses set plan_id = p.id, datos = b.datos || v_datos, mp_preapproval_id = null, mp_estado = null, updated_at = now()
     where id = b.id returning * into b;
  else
    v_base := trim(both '-' from regexp_replace(lower(translate(v_nombre, 'áéíóúüñÁÉÍÓÚÜÑ', 'aeiouunAEIOUUN')), '[^a-z0-9]+', '-', 'g'));
    if v_base = '' then v_base := 'cliente'; end if;
    v_slug := v_base;
    while exists (select 1 from businesses where slug = v_slug) loop
      v_i := v_i + 1; v_slug := v_base || '-' || v_i;
    end loop;
    insert into businesses (name, slug, email, estado, plan_id, datos, ajustes)
    values (v_nombre, v_slug, v_email, 'pendiente_pago', p.id, v_datos, '{}'::jsonb)
    returning * into b;
  end if;

  insert into altas_pendientes (business_id, logo_b64, logo_mime) values (b.id, p_logo_b64, coalesce(p_logo_mime, 'image/png'))
  on conflict (business_id) do update set logo_b64 = excluded.logo_b64, logo_mime = excluded.logo_mime, created_at = now();
  insert into eventos (business_id, tipo, detalle) values (b.id, 'alta_formulario', jsonb_build_object('plan', p.id, 'email', v_email));

  return jsonb_build_object('ok', true, 'business_id', b.id, 'email', v_email, 'nombre', v_nombre,
    'plan', jsonb_build_object('id', p.id, 'nombre', p.nombre, 'precio', p.precio_ars, 'dias', p.dias_duracion,
                               'mensual', p.dias_duracion is null),
    'servicio', coalesce((select valor from configuracion where clave = 'nombre_servicio'), 'Multiredes'),
    'url_pagina', coalesce((select valor from configuracion where clave = 'url_pagina'), ''));
end $$;
revoke all on function public.registrar_alta(text, text, jsonb, text, text) from public, anon, authenticated;
grant execute on function public.registrar_alta(text, text, jsonb, text, text) to service_role;
