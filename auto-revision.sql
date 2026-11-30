-- Control automático de las facturas que suben los profesores y proveedores.
-- Si todo coincide con el pedido, la factura queda aprobada; si no, queda "observada"
-- para que el área de Proveedores decida.
create or replace function public.auto_revisar_factura() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  d jsonb := new.data;
  chk jsonb := d->'check';
  le jsonb := d->'check'->'leido';
  ped jsonb; pv jsonb;
  club text; dprov text; emi text; rec text; num text;
  tot numeric; est numeric;
  ok boolean := true;
  motivos text[] := '{}';
begin
  if public.mi_rol() is distinct from 'proveedor' then return null; end if;
  if coalesce(chk->>'estado', '') <> 'ok' or le is null then ok := false; motivos := array_append(motivos, 'La lectura del PDF encontró diferencias'::text); end if;
  select data into ped from public.pedidos where id = d->>'pedido' and prov_id = new.prov_id;
  if ped is null then ok := false; motivos := array_append(motivos, 'No corresponde a un pedido'::text); end if;
  select data into pv from public.proveedores where id = new.prov_id;
  dprov := regexp_replace(coalesce(pv->>'cuit', ''), '\D', '', 'g');
  emi := regexp_replace(coalesce(le->>'cuitEmisor', ''), '\D', '', 'g');
  rec := regexp_replace(coalesce(le->>'cuitReceptor', ''), '\D', '', 'g');
  select regexp_replace(coalesce(data->'v'->>'cuitClub', ''), '\D', '', 'g') into club from public.config where id = 'cfg';
  if dprov = '' or emi = '' then ok := false; motivos := array_append(motivos, 'Sin CUIT del emisor'::text);
  elsif length(dprov) = 11 and emi <> dprov then ok := false; motivos := array_append(motivos, 'El emisor no es el profesor'::text);
  elsif length(dprov) < 11 and substr(emi, 3, 8) <> lpad(dprov, 8, '0') then ok := false; motivos := array_append(motivos, 'El emisor no es el profesor'::text);
  end if;
  if coalesce(club, '') <> '' and rec <> club then ok := false; motivos := array_append(motivos, 'No está a nombre del club'::text); end if;
  begin tot := nullif(le->>'total', '')::numeric; exception when others then tot := null; end;
  est := coalesce(nullif(ped->>'montoEst', '')::numeric, 0);
  if tot is null then ok := false; motivos := array_append(motivos, 'Sin importe'::text);
  elsif est > 0 and abs(tot - est) > greatest(1, est * 0.01) then ok := false; motivos := array_append(motivos, 'El importe no coincide con lo pedido'::text); end if;
  if coalesce(le->>'cae', '') !~ '^\d{14}$' then ok := false; motivos := array_append(motivos, 'Sin CAE'::text); end if;
  num := regexp_replace(coalesce(d->>'numero', ''), '\D', '', 'g');
  if num = '' then ok := false; motivos := array_append(motivos, 'Sin número de factura'::text); end if;
  if coalesce(le->>'fecha', '') !~ '^\d{4}-\d{2}-\d{2}$' then ok := false; motivos := array_append(motivos, 'Sin fecha de emisión'::text);
  elsif le->>'fecha' > to_char(now() at time zone 'America/Argentina/Buenos_Aires', 'YYYY-MM-DD') then ok := false; motivos := array_append(motivos, 'Fecha de emisión futura'::text);
  elsif coalesce(ped->>'creado', '') <> '' and le->>'fecha' < ped->>'creado' then ok := false; motivos := array_append(motivos, 'La fecha es anterior al pedido de factura'::text);
  end if;
  if num <> '' and exists (select 1 from public.facturas f where f.prov_id = new.prov_id and f.id <> new.id
       and coalesce(f.data->>'estado', '') <> 'rechazada'
       and regexp_replace(coalesce(f.data->>'numero', ''), '\D', '', 'g') = num) then
    ok := false; motivos := array_append(motivos, 'Número de factura repetido'::text);
  end if;
  if ok then
    update public.facturas set data = data || jsonb_build_object('estado', 'aprobada', 'aprobadaAuto', true, 'aprobadaEn', now()), updated_at = now() where id = new.id;
  else
    update public.facturas set data = data || jsonb_build_object('observada', true, 'motivosAuto', to_jsonb(motivos)), updated_at = now() where id = new.id;
  end if;
  return null;
end $$;
drop trigger if exists trg_auto_revisar on public.facturas;
create trigger trg_auto_revisar after insert on public.facturas for each row execute function public.auto_revisar_factura();
