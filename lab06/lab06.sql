-- Лабораторная работа №6. JSONB и сравнение планов выполнения.
BEGIN;
SET LOCAL jit = off;

ALTER TABLE products ADD COLUMN IF NOT EXISTS attributes jsonb NOT NULL DEFAULT '{}'::jsonb;

-- Обновляем профиль только у товаров без характеристик.
UPDATE products AS p
SET attributes = CASE c.name
    WHEN 'Смартфоны' THEN jsonb_build_object(
        'brand', 'Марка ' || (p.id / 10 % 6 + 1),
        'screen_inches', 6.1 + (p.id / 10 % 5) * 0.1,
        'storage_gb', (ARRAY[64, 128, 256, 512])[(p.id / 10 % 4)::integer + 1],
        'dimensions', jsonb_build_object('width_mm', 70 + p.id % 9, 'height_mm', 150 + p.id % 13)
    )
    WHEN 'Ноутбуки' THEN jsonb_build_object(
        'ram_gb', (ARRAY[8, 16, 32])[(p.id / 10 % 3)::integer + 1],
        'processor', 'Модель ' || (p.id / 10 % 8 + 1)
    )
    WHEN 'Книги' THEN jsonb_build_object(
        'author', 'Автор ' || (p.id / 10 % 20 + 1), 'pages', 100 + p.id % 500, 'year', 2000 + p.id % 26
    )
    WHEN 'Художественная литература' THEN jsonb_build_object(
        'author', 'Автор ' || (p.id / 10 % 20 + 1), 'pages', 100 + p.id % 500, 'year', 2000 + p.id % 26
    )
    ELSE jsonb_build_object('weight_g', 100 + p.id % 2000, 'material', 'ткань')
END || jsonb_build_object('color', CASE WHEN p.id / 10 % 17 = 0 THEN 'black' ELSE 'white' END)
FROM categories AS c
WHERE c.id = p.category_id AND p.attributes = '{}'::jsonb;

COMMIT;
BEGIN;
SET LOCAL jit = off;

SELECT id, attributes -> 'screen_inches' AS screen_json,
       attributes ->> 'brand' AS brand, (attributes ->> 'storage_gb')::integer AS storage_gb,
       attributes #>> '{dimensions,width_mm}' AS width_mm
FROM products
WHERE attributes ? 'dimensions'
ORDER BY id
LIMIT 8;

SELECT COUNT(*) FILTER (WHERE attributes <> '{}'::jsonb) AS products_with_attributes,
       COUNT(*) FILTER (WHERE attributes ? 'author') AS products_with_author,
       COUNT(*) FILTER (WHERE attributes @> '{"color": "black"}') AS black_products
FROM products;

-- Сохраняем тексты Q1–Q4, чтобы планы сравнивали одинаковые запросы.
CREATE TEMP TABLE plan_queries (id integer, query text);
INSERT INTO plan_queries VALUES
    (1, 'SELECT id, title, price FROM products WHERE category_id = 4 AND price BETWEEN 15000 AND 17000'),
    (2, 'SELECT order_id, quantity FROM order_items WHERE product_id = 1'),
    (3, 'SELECT score FROM reviews WHERE product_id = 1'),
    (4, $$SELECT id, title FROM products WHERE category_id = 4 AND attributes @> '{"color": "black"}'$$);

-- Удаляем только индексы этой работы для повторяемого замера «до».
DROP INDEX IF EXISTS idx_products_category_price, idx_products_attributes_gin,
    idx_order_items_product, idx_reviews_product, idx_orders_status_created;

ANALYZE products;
ANALYZE order_items;
ANALYZE reviews;
ANALYZE orders;

\echo Планы до добавления индексов (Q1–Q4)
SELECT 'EXPLAIN (ANALYZE, BUFFERS) ' || query FROM plan_queries ORDER BY id
\gexec

CREATE INDEX idx_products_category_price ON products (category_id, price);
CREATE INDEX idx_products_attributes_gin ON products USING gin (attributes);
CREATE INDEX idx_order_items_product ON order_items (product_id);
CREATE INDEX idx_reviews_product ON reviews (product_id);
CREATE INDEX idx_orders_status_created ON orders (status, created_at);

COMMIT;
BEGIN;
SET LOCAL jit = off;

\echo Планы после добавления индексов (Q1–Q4)
SELECT 'EXPLAIN (ANALYZE, BUFFERS) ' || query FROM plan_queries ORDER BY id
\gexec
DROP TABLE plan_queries;

SELECT indexname, pg_size_pretty(pg_relation_size(format('%I.%I', schemaname, indexname)::regclass)) AS size
FROM pg_indexes
WHERE schemaname = current_schema() AND indexname LIKE 'idx_%'
ORDER BY indexname;

-- Одинаковая вставка 50 000 строк в пустую таблицу до и после индексации.
CREATE TEMP TABLE insert_benchmark (
    category_id integer, price numeric(12,2), attributes jsonb
) ON COMMIT DROP;

\echo Вставка без индексов
EXPLAIN (ANALYZE, BUFFERS)
INSERT INTO insert_benchmark
SELECT g % 10 + 1, 100 + g % 10000, jsonb_build_object('color', g % 6, 'code', g)
FROM generate_series(1, 50000) AS g;

TRUNCATE insert_benchmark;
CREATE INDEX ON insert_benchmark (category_id, price);
CREATE INDEX ON insert_benchmark (price);
CREATE INDEX ON insert_benchmark USING gin (attributes);

\echo Вставка с тремя индексами
EXPLAIN (ANALYZE, BUFFERS)
INSERT INTO insert_benchmark
SELECT g % 10 + 1, 100 + g % 10000, jsonb_build_object('color', g % 6, 'code', g)
FROM generate_series(1, 50000) AS g;

COMMIT;
