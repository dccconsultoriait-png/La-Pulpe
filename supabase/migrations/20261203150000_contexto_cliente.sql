-- Contexto del negocio editable desde la app (pestaña "Mi negocio").
-- El cliente escribe a quién le habla, qué lo diferencia, qué quiere lograr y qué evitar.
-- Se guarda en datos.contexto y además se arma datos.descripcion con todo eso junto,
-- porque es el campo que ya leen los flujos de videos y fotos al pedirle los textos a Claude
-- (así no hay que tocar n8n).

create or replace function public.guardar_contexto(p_token uuid, p_contexto jsonb)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  b businesses%rowtype;
  c jsonb;
  t text := '';
  f text;
begin
  select * into b from businesses where token_subida = p_token;
  if not found then
    return jsonb_build_object('ok', false, 'error', 'Este link no es válido. Pedile uno nuevo a Multiredes.');
  end if;

  c := jsonb_strip_nulls(jsonb_build_object(
    'que_hace',    nullif(left(trim(coalesce(p_contexto->>'que_hace', '')), 200), ''),
    'descripcion', nullif(left(trim(coalesce(p_contexto->>'descripcion', '')), 400), ''),
    'publico',     nullif(left(trim(coalesce(p_contexto->>'publico', '')), 400), ''),
    'diferencial', nullif(left(trim(coalesce(p_contexto->>'diferencial', '')), 400), ''),
    'objetivo',    nullif(left(trim(coalesce(p_contexto->>'objetivo', '')), 300), ''),
    'evitar',      nullif(left(trim(coalesce(p_contexto->>'evitar', '')), 300), ''),
    'ejemplo',     nullif(left(trim(coalesce(p_contexto->>'ejemplo', '')), 120), ''),
    'actualizado', to_jsonb(now())));

  if coalesce(c->>'que_hace', '') = '' then
    return jsonb_build_object('ok', false, 'error', 'Contanos a qué se dedica tu negocio.');
  end if;

  -- Descripción que leen los flujos: todo el contexto en una sola línea
  t := coalesce(c->>'descripcion', '');
  if c ? 'publico'     then t := t || case when t = '' then '' else '. ' end || 'Le habla a: ' || (c->>'publico'); end if;
  if c ? 'diferencial' then t := t || case when t = '' then '' else '. ' end || 'Lo diferencia: ' || (c->>'diferencial'); end if;
  if c ? 'objetivo'    then t := t || case when t = '' then '' else '. ' end || 'Qué busca con sus redes: ' || (c->>'objetivo'); end if;
  if c ? 'evitar'      then t := t || case when t = '' then '' else '. ' end || 'Evitar en los textos: ' || (c->>'evitar'); end if;

  update businesses set
    datos = datos
            || jsonb_build_object('contexto', c, 'rubro', c->>'que_hace', 'descripcion', nullif(t, ''))
            || case when coalesce(trim(p_contexto->>'tono'), '') <> ''
                    then jsonb_build_object('tono', left(trim(p_contexto->>'tono'), 200)) else '{}'::jsonb end,
    updated_at = now()
  where id = b.id;

  -- jsonb || con descripcion null la borraría: si quedó vacía, sacamos la clave
  update businesses set datos = datos - 'descripcion' where id = b.id and datos->'descripcion' = 'null'::jsonb;

  insert into eventos (business_id, tipo, detalle) values (b.id, 'cambio_contexto', c);
  return jsonb_build_object('ok', true);
end $$;

revoke all on function public.guardar_contexto(uuid, jsonb) from public;
grant execute on function public.guardar_contexto(uuid, jsonb) to anon, authenticated, service_role;

-- La app recibe el contexto actual para mostrarlo en "Mi negocio" y usar su ejemplo
create or replace function public.pagina_cliente(p_token uuid)
 returns jsonb
 language plpgsql
 stable security definer
 set search_path to 'public'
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
    'contexto', coalesce(b.datos->'contexto',
                         jsonb_strip_nulls(jsonb_build_object('que_hace', b.datos->>'rubro',
                                                              'descripcion', b.datos->>'descripcion'))),
    'contexto_completo', (b.datos->'contexto') is not null
                         and coalesce(b.datos->'contexto'->>'publico', '') <> '',
    'tono', b.datos->>'tono',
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
