-- Painel de F&B — o período acaba hoje, e não no registo mais recente.
--
-- ===========================================================================
-- A CORRER NO SQL EDITOR (uma vez, tudo de seguida)
-- ===========================================================================
--
-- O problema (14/12/2026): o painel do Gravity mostrava «dezembro · 1 a 17»
-- quando só havia faturação até dia 13. Havia uma linha em `fb_billing` com
-- data de 17/12 (um jantar de evento de 325 €, 10 covers, lançado a 9/12 pelo
-- Valentina's). A função tomava o `max(service_date)` como «até onde há dados»,
-- e por isso:
--   - em 2026 somava de 1 a 17, com os dias 14, 15 e 16 vazios;
--   - em 2025 somava de 1 a 17, com todos os dias preenchidos;
--   - o acumulado do ano também ia até 17/12 em 2025.
-- A faturação aparecia a −30,7% quando, de 1 a 13, estava a −11,7%; os covers a
-- −24,4% quando estavam a −0,4%.
--
-- A correção: o «até» passa a ser o último dia com registo QUE NÃO SEJA
-- FUTURO, contado na hora de Lisboa (a base de dados está em UTC). Uma linha
-- com data à frente continua guardada e aparece no gráfico do dia a dia desse
-- mês, mas deixa de mexer no período, no homólogo e no acumulado. Quando esse
-- dia chegar, entra sozinha.
--
-- Só muda a primeira linha do corpo (`select max(service_date) ...`). O resto
-- é a função tal como estava na base de dados a 14/12/2026, copiada para aqui
-- porque até agora só existia no Supabase.
--
-- Isto não resolve a linha de 17/12 em si: se a data estiver errada, corrige-se
-- em F&B → Dia.

create or replace function public.fb_dashboard_calc(p_hotel uuid, p_ano integer, p_mes integer default null::integer)
 returns jsonb
 language plpgsql
 stable
 set search_path to 'public'
as $function$
declare
  v_ate date; v_corrente boolean;
  ini_a date; fim_a date; ini_b date; fim_b date; rot text; alinhado boolean;
  r jsonb;
begin
  -- até onde há dados: o último dia preenchido, mas nunca depois de hoje
  -- (um registo lançado com data futura não pode esticar o período)
  select max(service_date) into v_ate from public.v_fb_dia
  where hotel_id = p_hotel
    and service_date <= (now() at time zone 'Europe/Lisbon')::date;
  if v_ate is null then return jsonb_build_object('vazio', true); end if;
  v_corrente := p_ano = extract(year from v_ate)::int;

  if p_mes is null then
    ini_a := make_date(p_ano, 1, 1);
    fim_a := least(make_date(p_ano, 12, 31), v_ate);
    ini_b := make_date(p_ano - 1, 1, 1);
    fim_b := case when v_corrente
                  then make_date(p_ano - 1, extract(month from v_ate)::int,
                                 extract(day from v_ate)::int)
                  else make_date(p_ano - 1, 12, 31) end;
    rot := case when v_corrente then p_ano || ' até ' || to_char(v_ate, 'DD/MM') else p_ano::text end;
    alinhado := v_corrente;
  else
    ini_a := make_date(p_ano, p_mes, 1);
    fim_a := least((ini_a + interval '1 month - 1 day')::date, v_ate);
    ini_b := make_date(p_ano - 1, p_mes, 1);
    alinhado := v_corrente and p_mes = extract(month from v_ate)::int;
    fim_b := case when alinhado
                  then make_date(p_ano - 1, p_mes, extract(day from v_ate)::int)
                  else (ini_b + interval '1 month - 1 day')::date end;
    rot := p_mes || '/' || p_ano;
  end if;

  select jsonb_build_object(
    'ate', v_ate, 'rot', rot, 'alinhado', alinhado,
    'mesAtual', extract(month from v_ate)::int,
    'anoAtual', extract(year from v_ate)::int,

    'periodo', jsonb_build_object(
      'aEur', (select soma_arr(eur) from v_fb_dia where hotel_id=p_hotel and service_date between ini_a and fim_a),
      'aPax', (select soma_arr(pax) from v_fb_dia where hotel_id=p_hotel and service_date between ini_a and fim_a),
      'bEur', (select soma_arr(eur) from v_fb_dia where hotel_id=p_hotel and service_date between ini_b and fim_b),
      'bPax', (select soma_arr(pax) from v_fb_dia where hotel_id=p_hotel and service_date between ini_b and fim_b)),

    'acumulado', jsonb_build_object(
      'aEur', (select soma_arr(eur) from v_fb_dia where hotel_id=p_hotel
                and service_date between make_date(p_ano,1,1) and least(make_date(p_ano,12,31), v_ate)),
      'aPax', (select soma_arr(pax) from v_fb_dia where hotel_id=p_hotel
                and service_date between make_date(p_ano,1,1) and least(make_date(p_ano,12,31), v_ate)),
      'bEur', (select soma_arr(eur) from v_fb_dia where hotel_id=p_hotel
                and service_date between make_date(p_ano-1,1,1) and
                  case when v_corrente then make_date(p_ano-1, extract(month from v_ate)::int,
                                                      extract(day from v_ate)::int)
                       else make_date(p_ano-1,12,31) end),
      'bPax', (select soma_arr(pax) from v_fb_dia where hotel_id=p_hotel
                and service_date between make_date(p_ano-1,1,1) and
                  case when v_corrente then make_date(p_ano-1, extract(month from v_ate)::int,
                                                      extract(day from v_ate)::int)
                       else make_date(p_ano-1,12,31) end)),

    'mensal', (select jsonb_agg(jsonb_build_object(
        'm', m, 'aEur', ae, 'aPax', ap, 'bEur', be, 'bPax', bp) order by m)
      from (
        select g.m,
          (select soma_arr(eur) from v_fb_dia d where d.hotel_id=p_hotel
             and d.service_date between make_date(p_ano,g.m,1)
                 and (make_date(p_ano,g.m,1) + interval '1 month - 1 day')::date) ae,
          (select soma_arr(pax) from v_fb_dia d where d.hotel_id=p_hotel
             and d.service_date between make_date(p_ano,g.m,1)
                 and (make_date(p_ano,g.m,1) + interval '1 month - 1 day')::date) ap,
          (select soma_arr(eur) from v_fb_dia d where d.hotel_id=p_hotel
             and d.service_date between make_date(p_ano-1,g.m,1)
                 and (make_date(p_ano-1,g.m,1) + interval '1 month - 1 day')::date) be,
          (select soma_arr(pax) from v_fb_dia d where d.hotel_id=p_hotel
             and d.service_date between make_date(p_ano-1,g.m,1)
                 and (make_date(p_ano-1,g.m,1) + interval '1 month - 1 day')::date) bp
        from generate_series(1,12) g(m)) x),

    'semana', (select jsonb_agg(jsonb_build_object(
        'dow', dow, 'aEur', ae, 'aPax', ap, 'bEur', be, 'bPax', bp) order by dow)
      from (
        select g.dow,
          (select array(select round(avg(e.v),2) from v_fb_dia d,
              lateral unnest(d.eur) with ordinality e(v,i)
              where d.hotel_id=p_hotel and extract(isodow from d.service_date)=g.dow
                and d.service_date between make_date(p_ano,1,1) and fim_a group by e.i order by e.i)) ae,
          (select array(select round(avg(e.v),2) from v_fb_dia d,
              lateral unnest(d.pax) with ordinality e(v,i)
              where d.hotel_id=p_hotel and extract(isodow from d.service_date)=g.dow
                and d.service_date between make_date(p_ano,1,1) and fim_a group by e.i order by e.i)) ap,
          (select array(select round(avg(e.v),2) from v_fb_dia d,
              lateral unnest(d.eur) with ordinality e(v,i)
              where d.hotel_id=p_hotel and extract(isodow from d.service_date)=g.dow
                and d.service_date between make_date(p_ano-1,1,1)
                    and fim_a - 364 group by e.i order by e.i)) be,
          (select array(select round(avg(e.v),2) from v_fb_dia d,
              lateral unnest(d.pax) with ordinality e(v,i)
              where d.hotel_id=p_hotel and extract(isodow from d.service_date)=g.dow
                and d.service_date between make_date(p_ano-1,1,1)
                    and fim_a - 364 group by e.i order by e.i)) bp
        from generate_series(1,7) g(dow)) x),

    'diario', case when p_mes is null then null else (
      select jsonb_agg(jsonb_build_object(
        'd', dia, 'dow', extract(isodow from dia)::int, 'bData', dia - 364,
        'aEur', a.eur, 'aPax', a.pax, 'bEur', b.eur, 'bPax', b.pax) order by dia)
      from (select generate_series(make_date(p_ano,p_mes,1),
                                   (make_date(p_ano,p_mes,1) + interval '1 month - 1 day')::date,
                                   interval '1 day')::date as dia) g
      left join v_fb_dia a on a.hotel_id=p_hotel and a.service_date = g.dia
      left join v_fb_dia b on b.hotel_id=p_hotel and b.service_date = g.dia - 364
      where a.service_date is not null or b.service_date is not null) end,

    'off', (select jsonb_agg(jsonb_build_object('m', m, 'pa', pa, 'pax', px, 'v', v) order by m)
      from (
        select to_char(service_date,'YYYY-MM') m,
          round(sum(coalesce(bf_offcheck,0)))::int pa,
          round(sum(coalesce(lunch_offcheck_pax,0)+coalesce(dinner_offcheck_pax,0)))::int px,
          round(sum(coalesce(vip_offcheck_value,0)+coalesce(lunch_offcheck_value,0)
                    +coalesce(dinner_offcheck_value,0)),2) v
        from public.fb_billing
        where hotel_id=p_hotel and service_date >= make_date(p_ano-1,1,1)
          and service_date <= fim_a
        group by 1) o),

    'offNomes', (select jsonb_agg(jsonb_build_object('n', nome, 'x', vezes, 'v', valor))
      from (
        select initcap(trim(nome)) nome, count(*)::int vezes, round(sum(v),2) valor
        from (
          select lunch_offcheck_name nome, coalesce(lunch_offcheck_value,0) v
          from public.fb_billing
          where hotel_id=p_hotel and service_date between ini_a and fim_a
            and coalesce(trim(lunch_offcheck_name),'') <> ''
          union all
          select dinner_offcheck_name, coalesce(dinner_offcheck_value,0)
          from public.fb_billing
          where hotel_id=p_hotel and service_date between ini_a and fim_a
            and coalesce(trim(dinner_offcheck_name),'') <> ''
        ) t group by 1 order by 3 desc limit 8) n)
  ) into r;

  return r;
end;
$function$;
