-- ============================================================
-- 052_listas_rapidas.sql
-- Rode ANTES do push do hub desta leva (o hub passa a chamar
-- artigos_recentes).
--
-- "Todos", as coleções, as fontes e o Início às vezes abriam vazios. A
-- lista ordenava TODAS as notícias das fontes da pessoa (~25 mil) pra
-- mostrar 30; com o banco frio (dados fora da memória), isso lia ~130 MB
-- do disco e passava dos 8 s que o Supabase dá a cada consulta de
-- usuário. A consulta caía, e o hub mostrava "Nada por aqui".
--
-- 1) Índice por fonte e data de publicação: cada fonte entrega direto as
--    suas mais recentes.
-- 2) artigos_recentes(): as mais recentes de cada fonte da pessoa (só o
--    que a página precisa) e, delas, as da página. Mesmas colunas da view
--    artigos_do_usuario.
-- 3) feed_principal() do mesmo jeito, e o "não repetir o que já veio das
--    fontes" passa a usar os índices (9 s -> 0,3 s medidos em 25/11).
-- ============================================================

set lock_timeout = '5s';

begin;

-- 1) índice ------------------------------------------------------------------

create index if not exists idx_articles_feed_publicado
  on articles (feed_id, published_at desc nulls last, id);

-- 2) lista das fontes da pessoa -------------------------------------------------

create or replace function artigos_recentes(
  p_limite int default 30,
  p_offset int default 0,
  p_fonte uuid default null,   -- só uma fonte (sources.id)
  p_topico uuid default null   -- só uma coleção (topics.id)
)
returns setof artigos_do_usuario
language sql
stable
security invoker
set search_path = public
as $$
  select a.id, a.title, a.url, a.author, a.content, a.ai_summary, a.category, a.image_url,
         a.published_at, a.collected_at, a.palavras_chave, a.feed_id,
         s.id, s.name, s.url, s.topic_id, a.temas, a.entidades, a.historia_id, a.busca
  from sources s
  cross join lateral (
    -- cada fonte entrega no máximo o que a página pode precisar
    select * from articles a
    where a.feed_id = s.feed_id
    order by a.published_at desc nulls last, a.id
    limit least(greatest(p_limite, 1), 100) + greatest(p_offset, 0)
  ) a
  where (p_fonte is null or s.id = p_fonte)
    and (p_topico is null or s.topic_id = p_topico)
  order by a.published_at desc nulls last, a.id
  limit least(greatest(p_limite, 1), 100) offset greatest(p_offset, 0);
$$;

revoke execute on function artigos_recentes(int, int, uuid, uuid) from public, anon;
grant execute on function artigos_recentes(int, int, uuid, uuid) to authenticated;

-- 3) Início ---------------------------------------------------------------------

create or replace function feed_principal(p_limite int default 30, p_offset int default 0)
returns table (
  id uuid, title text, url text, author text, content text, ai_summary text, category text, image_url text,
  published_at timestamptz, collected_at timestamptz, fonte_id uuid, fonte_nome text, fonte_url text,
  origem text, temas text[], entidades jsonb, motivo text
)
language sql
stable
security invoker
set search_path = public
as $$
  with meus as (
    select tipo, chave, rotulo from seguindo where user_id = (select auth.uid())
  ),
  chaves as (
    select coalesce(array_agg(chave) filter (where tipo = 'tema'), '{}') as temas,
           coalesce(array_agg(chave) filter (where tipo = 'nome'), '{}') as nomes
    from meus
  ),
  -- dos sites do catálogo, só o que fala dos temas seguidos, uma por
  -- história, e nada que já venha das fontes da pessoa (a mesma URL ou a
  -- mesma história). As duas checagens separadas, cada uma no seu índice
  -- (antes, um "ou" numa só lia a view inteira pra cada notícia).
  dos_temas as (
    select distinct on (coalesce(c.historia_id::text, c.url))
           c.id, c.title, c.url, c.author, c.content, c.ai_summary, coalesce(c.category, f.category) as category,
           c.image_url, c.published_at, c.collected_at, f.id as fonte_id, f.name as fonte_nome, f.url as fonte_url,
           'catalogo'::text as origem, c.temas, c.entidades,
           (select string_agg(m.rotulo, ', ' order by m.rotulo) from meus m
            where (m.tipo = 'tema' and m.chave = any(c.temas))
               or (m.tipo = 'nome' and m.chave = any(c.palavras_chave))) as motivo
    from catalog_articles c
    join feed_catalog f on f.id = c.catalog_id, chaves k
    where c.collected_at > now() - interval '3 days'
      and (c.temas && k.temas or c.palavras_chave && k.nomes)
      and not exists (select 1 from sources s join articles a on a.feed_id = s.feed_id and a.url = c.url)
      and not (c.historia_id is not null and exists (
        select 1 from articles a join sources s on s.feed_id = a.feed_id where a.historia_id = c.historia_id))
    order by coalesce(c.historia_id::text, c.url), coalesce(c.published_at, c.collected_at) desc
  ),
  -- das fontes da pessoa, só as mais recentes de cada uma (o que a página
  -- pode precisar), como em artigos_recentes
  das_fontes as (
    select a.id, a.title, a.url, a.author, a.content, a.ai_summary, a.category, a.image_url,
           a.published_at, a.collected_at, s.id as fonte_id, s.name as fonte_nome, s.url as fonte_url,
           'usuario'::text as origem, a.temas, a.entidades, null::text as motivo
    from sources s
    cross join lateral (
      select * from articles a
      where a.feed_id = s.feed_id
      order by a.published_at desc nulls last, a.id
      limit greatest(1, least(p_limite, 60)) + greatest(0, p_offset)
    ) a
  )
  select x.* from (
    select * from das_fontes
    union all
    select * from dos_temas
  ) x
  order by x.published_at desc nulls last, x.id
  limit greatest(1, least(p_limite, 60)) offset greatest(0, p_offset);
$$;

commit;
