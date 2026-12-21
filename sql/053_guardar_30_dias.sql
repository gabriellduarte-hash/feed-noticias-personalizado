-- ============================================================
-- 053_guardar_30_dias.sql
-- Pode rodar antes ou depois do push. Rode longe dos minutos :00 e :20
-- (resumo e coleta) e em DUAS VEZES, como está abaixo.
--
-- O banco passou do limite do plano grátis do Supabase (500 MB): 691 MB
-- em 21/12, 485 MB só em notícias das fontes (87 mil, desde 8/10). Chegam
-- ~1.400 por dia (~7 MB). O coletor passa a guardar 30 dias
-- (coletar.DIAS_GUARDADOS) e apaga as mais antigas toda hora; o catálogo
-- continua com 14. Assim o banco fica em ~415 MB.
-- As salvas pra ler depois ficam (hoje, 2 com mais de 30 dias). As
-- marcações de "lida" saem junto; as histórias que ficarem sem notícia,
-- o agrupar.py apaga na coleta seguinte.
-- ============================================================

-- PASSO 1: apaga as notícias com mais de 30 dias (~47.700 em 21/12).
-- Rode só este bloco.

delete from articles a
where a.collected_at < now() - interval '30 days'
  and not exists (select 1 from saved_articles s where s.article_id = a.id);


-- PASSO 2: devolve o espaço. Depois de um DELETE, o Postgres reaproveita
-- o espaço das linhas apagadas, mas o tamanho do banco não diminui: o
-- VACUUM FULL reescreve a tabela só com o que sobrou.
-- Rode SOZINHO (selecione só a linha e clique em Run): ele não roda junto
-- de outros comandos. Leva de segundos a 1-2 minutos, e enquanto isso o
-- hub não consegue ler as notícias (mostra "Tentar de novo").
-- Se der erro de espaço em disco, nada se perde: me avise.

vacuum full analyze articles;


-- Conferência (pode rodar junto com qualquer coisa):
-- select pg_size_pretty(pg_database_size(current_database())) as banco,
--        pg_size_pretty(pg_total_relation_size('articles')) as noticias,
--        (select min(collected_at)::date from articles) as mais_antiga;
