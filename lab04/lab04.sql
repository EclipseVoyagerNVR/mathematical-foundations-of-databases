-- Лабораторная работа №4. Оконные функции.
BEGIN;

-- 1. Распределяем исходные 1000 заказов по 120 дням. Продавцы
-- распределяются независимо от категорий, чтобы сравнивать их доли.
UPDATE orders
SET created_at = TIMESTAMPTZ '2026-01-01 09:00:00+00'
    + ((id - 1) % 120)::integer * INTERVAL '1 day'
WHERE id BETWEEN 1 AND 1000;

UPDATE products
SET seller_id = ((id - 1) + (id - 1) / 10) % 10 + 1
WHERE id BETWEEN 1 AND 1200;

SELECT COUNT(*) AS orders_count,
       COUNT(DISTINCT (created_at AT TIME ZONE 'UTC')::date) AS distinct_days
FROM orders
WHERE id BETWEEN 1 AND 1000;

-- 2. При равной цене RANK пропускает места, а DENSE_RANK нет.
SELECT id, title, category_id, price,
       ROW_NUMBER() OVER (PARTITION BY category_id ORDER BY price DESC, id) AS row_num,
       RANK() OVER price_order AS price_rank,
       DENSE_RANK() OVER price_order AS dense_price_rank
FROM products
WINDOW price_order AS (PARTITION BY category_id ORDER BY price DESC)
ORDER BY category_id, row_num
LIMIT 30;

-- 3. Три наиболее дорогих товара каждой категории.
WITH ranked_products AS (
    SELECT id, category_id, title, price,
           ROW_NUMBER() OVER (
               PARTITION BY category_id ORDER BY price DESC, id
           ) AS position
    FROM products
)
SELECT * FROM ranked_products
WHERE position <= 3
ORDER BY category_id, position;

-- 4. Выручка по дням, нарастающий итог, скользящее среднее за 7 дней
-- и сравнение с соседними днями. Пустые дни имеют выручку 0.
WITH order_days AS (
    SELECT id, status, (created_at AT TIME ZONE 'UTC')::date AS sale_day
    FROM orders
),
days AS (
    SELECT first_day + offset_days AS sale_day
    FROM (SELECT MIN(sale_day) AS first_day, MAX(sale_day) AS last_day FROM order_days) AS limits
    CROSS JOIN LATERAL generate_series(0, last_day - first_day) AS offsets(offset_days)
),
sales AS (
    SELECT o.sale_day, SUM(oi.quantity * oi.unit_price) AS revenue
    FROM order_days AS o
    JOIN order_items AS oi ON oi.order_id = o.id
    WHERE o.status IN ('paid', 'delivered')
    GROUP BY o.sale_day
),
daily AS (
    SELECT d.sale_day, COALESCE(s.revenue, 0) AS revenue
    FROM days AS d
    LEFT JOIN sales AS s USING (sale_day)
),
metrics AS (
    SELECT sale_day, revenue,
           SUM(revenue) OVER (ORDER BY sale_day ROWS UNBOUNDED PRECEDING) AS running_total,
           ROUND(AVG(revenue) OVER (ORDER BY sale_day ROWS BETWEEN 6 PRECEDING AND CURRENT ROW), 2)
               AS moving_average,
           LAG(revenue) OVER timeline AS prev_revenue,
           LEAD(revenue) OVER timeline AS next_revenue
    FROM daily
    WINDOW timeline AS (ORDER BY sale_day)
)
SELECT *, revenue - prev_revenue AS absolute_change,
       ROUND(100 * (revenue - prev_revenue) / NULLIF(prev_revenue, 0), 2) AS change_pct,
       running_total >= LAG(running_total) OVER (ORDER BY sale_day) AS running_total_ok
FROM metrics
ORDER BY sale_day;

-- 5. Доля продавца в выручке категории и контроль суммы долей.
WITH seller_category_sales AS (
    SELECT p.category_id, p.seller_id, SUM(oi.quantity * oi.unit_price) AS revenue
    FROM products AS p
    JOIN order_items AS oi ON oi.product_id = p.id
    JOIN orders AS o ON o.id = oi.order_id
    WHERE o.status IN ('paid', 'delivered')
    GROUP BY p.category_id, p.seller_id
),
shares AS (
    SELECT *, 100 * revenue / SUM(revenue) OVER (PARTITION BY category_id) AS share_pct
    FROM seller_category_sales
)
SELECT category_id, seller_id, revenue, ROUND(share_pct, 2) AS share_pct,
       ROUND(SUM(share_pct) OVER (PARTITION BY category_id), 6) AS category_share_total
FROM shares
ORDER BY category_id, revenue DESC, seller_id;

-- 6. Сравнение оконного и группового вариантов. EXCEPT проверяет
-- совпадение самих строк в обе стороны.
WITH window_average AS (
    SELECT id, category_id, price, AVG(price) OVER (PARTITION BY category_id) AS avg_price
    FROM products
),
by_window AS (
    SELECT * FROM window_average WHERE price > avg_price
),
group_average AS (
    SELECT category_id, AVG(price) AS avg_price FROM products GROUP BY category_id
),
by_group AS (
    SELECT p.id, p.category_id, p.price, a.avg_price
    FROM products AS p
    JOIN group_average AS a USING (category_id)
    WHERE p.price > a.avg_price
)
SELECT (SELECT COUNT(*) FROM by_window) AS window_count,
       (SELECT COUNT(*) FROM by_group) AS grouped_count,
       NOT EXISTS (SELECT * FROM by_window EXCEPT SELECT * FROM by_group)
       AND NOT EXISTS (SELECT * FROM by_group EXCEPT SELECT * FROM by_window) AS results_match;

COMMIT;
