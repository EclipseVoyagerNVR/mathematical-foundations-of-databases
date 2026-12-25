-- Лабораторная работа №3. Соединения, CTE и представления.
BEGIN;

-- 1. Карточка товара с продавцом, категорией и остатком.
SELECT p.id, p.title, s.name AS seller, c.name AS category, st.quantity
FROM products AS p
JOIN sellers AS s ON s.id = p.seller_id
JOIN categories AS c ON c.id = p.category_id
JOIN stock AS st ON st.product_id = p.id
ORDER BY p.id
LIMIT 15;

-- 2. LEFT JOIN сохраняет товары без отзывов.
CREATE OR REPLACE VIEW v_products_without_reviews AS
SELECT p.id AS product_id, p.title AS product_title,
       p.price AS product_price, s.name AS seller_name, c.name AS category_name
FROM products AS p
JOIN sellers AS s ON s.id = p.seller_id
JOIN categories AS c ON c.id = p.category_id
LEFT JOIN reviews AS r ON r.product_id = p.id
WHERE r.id IS NULL;

SELECT *
FROM v_products_without_reviews
ORDER BY product_id
LIMIT 15;

-- 3. Сводка сохраняет в том числе пустые категории.
CREATE OR REPLACE VIEW v_category_stats AS
SELECT c.id AS category_id, c.name AS category_name, c.parent_id,
       COUNT(p.id) AS product_count, ROUND(AVG(p.price), 2) AS avg_price,
       MIN(p.price) AS min_price, MAX(p.price) AS max_price
FROM categories AS c
LEFT JOIN products AS p ON p.category_id = c.id
GROUP BY c.id;

SELECT * FROM v_category_stats ORDER BY category_id;

-- 4. HAVING отбирает продавцов по сумме оплаченных заказов.
SELECT s.id, s.name, SUM(oi.quantity * oi.unit_price) AS revenue
FROM sellers AS s
JOIN products AS p ON p.seller_id = s.id
JOIN order_items AS oi ON oi.product_id = p.id
JOIN payments AS pay ON pay.order_id = oi.order_id AND pay.status = 'paid'
GROUP BY s.id
HAVING SUM(oi.quantity * oi.unit_price) > 1000000
ORDER BY revenue DESC, s.id;

-- 5. Скалярный подзапрос сравнивает цену со средней по каталогу.
SELECT id, title, price
FROM products
WHERE price > (SELECT AVG(price) FROM products)
ORDER BY price DESC, id
LIMIT 15;

-- 6. IN выбирает продавцов книг и товаров дочерней категории.
SELECT id, name
FROM sellers
WHERE id IN (
    SELECT p.seller_id
    FROM products AS p
    JOIN categories AS c ON c.id = p.category_id
    LEFT JOIN categories AS parent ON parent.id = c.parent_id
    WHERE c.name = 'Книги' OR parent.name = 'Книги'
)
ORDER BY id;

-- 7. Коррелированный EXISTS проверяет наличие доступного по цене товара.
SELECT c.id, c.name
FROM categories AS c
WHERE EXISTS (
    SELECT 1 FROM products AS p
    WHERE p.category_id = c.id AND p.is_active AND p.price < 5000
)
ORDER BY c.id;

-- 8. Две независимые агрегации исключают размножение продаж отзывами.
WITH seller_sales AS (
    SELECT p.seller_id, SUM(oi.quantity * oi.unit_price) AS revenue,
           COUNT(*) AS sold_positions
    FROM order_items AS oi
    JOIN products AS p ON p.id = oi.product_id
    JOIN payments AS pay ON pay.order_id = oi.order_id AND pay.status = 'paid'
    GROUP BY p.seller_id
),
seller_reviews AS (
    SELECT p.seller_id, ROUND(AVG(r.score), 2) AS average_score,
           COUNT(*) AS review_count
    FROM reviews AS r
    JOIN products AS p ON p.id = r.product_id
    GROUP BY p.seller_id
)
SELECT s.id, s.name, sales.revenue, sales.sold_positions,
       r.average_score, COALESCE(r.review_count, 0) AS review_count
FROM seller_sales AS sales
JOIN sellers AS s ON s.id = sales.seller_id
LEFT JOIN seller_reviews AS r ON r.seller_id = s.id
ORDER BY sales.revenue DESC, s.id
LIMIT 5;

-- 9. Рекурсивный обход дерева от корней к дочерним категориям.
WITH RECURSIVE category_tree AS (
    SELECT id, parent_id, name::text AS path, 1 AS depth
    FROM categories
    WHERE parent_id IS NULL
    UNION ALL
    SELECT c.id, c.parent_id, t.path || ' / ' || c.name, t.depth + 1
    FROM categories AS c
    JOIN category_tree AS t ON c.parent_id = t.id
)
SELECT id, depth, path FROM category_tree ORDER BY path, id;

-- 10. Выручка только доставленных заказов, включая продавцов без продаж.
CREATE OR REPLACE VIEW v_seller_revenue AS
SELECT s.id AS seller_id, s.name AS seller_name,
       COUNT(DISTINCT o.id) AS delivered_orders_count,
       COALESCE(SUM(oi.quantity * oi.unit_price)
           FILTER (WHERE o.id IS NOT NULL), 0) AS total_revenue,
       COUNT(DISTINCT p.id) FILTER (WHERE o.id IS NOT NULL)
           AS products_in_delivered_orders
FROM sellers AS s
LEFT JOIN products AS p ON p.seller_id = s.id
LEFT JOIN order_items AS oi ON oi.product_id = p.id
LEFT JOIN orders AS o ON o.id = oi.order_id AND o.status = 'delivered'
GROUP BY s.id;

SELECT * FROM v_seller_revenue ORDER BY total_revenue DESC, seller_id;

-- 11. Проверка охвата представлений и сверка доставленной выручки по продавцам.
SELECT (SELECT COUNT(*) FROM v_products_without_reviews) AS products_without_reviews,
       (SELECT COUNT(*) FROM v_category_stats) AS category_count,
       (SELECT COUNT(*) FROM categories WHERE parent_id IS NULL) AS root_categories,
       (SELECT SUM(product_count) FROM v_category_stats) AS catalog_size;

WITH delivered_sales AS (
    SELECT p.seller_id, SUM(oi.quantity * oi.unit_price) AS revenue
    FROM orders AS o
    JOIN order_items AS oi ON oi.order_id = o.id
    JOIN products AS p ON p.id = oi.product_id
    WHERE o.status = 'delivered'
    GROUP BY p.seller_id
)
SELECT v.seller_id, v.total_revenue = COALESCE(d.revenue, 0) AS revenue_matches
FROM v_seller_revenue AS v
LEFT JOIN delivered_sales AS d ON d.seller_id = v.seller_id
ORDER BY v.seller_id;

COMMIT;
