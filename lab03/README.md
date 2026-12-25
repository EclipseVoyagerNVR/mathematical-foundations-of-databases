# Лабораторная работа №3. Соединения, CTE и представления

> [К оглавлению](https://github.com/EclipseVoyagerNVR/mathematical-foundations-of-databases/blob/main/README.md)

На данных из ЛР2 я собрал отчёты по каталогу, отзывам и продажам. Сначала соединяю таблицы, затем группирую строки и сохраняю часто используемые запросы в представлениях.

## Цель

Освоить соединения таблиц, группировку, подзапросы и общие табличные выражения. Сохранить типовые запросы в представлениях.

## Техническое задание и реализация

| Раздел | Конструкция | Задача |
| --- | --- | --- |
| 1 | INNER JOIN | Собрать карточку товара с категорией, продавцом и складским остатком |
| 2 | LEFT JOIN, IS NULL | Найти товары без отзывов |
| 3 | GROUP BY | Получить число товаров, среднюю, минимальную и максимальную цену по категориям |
| 4 | HAVING | Отобрать продавцов с выручкой по оплаченным заказам выше 1 млн руб. |
| 5–7 | Скалярный подзапрос, IN, EXISTS | Найти товары дороже средней цены, продавцов книг и категории с активными товарами дешевле 5000 руб. |
| 8 | Два CTE | Свести продажи и отзывы по продавцам после независимой агрегации |
| 9 | WITH RECURSIVE | Построить путь к каждой категории от её корня |
| 10–11 | VIEW, FILTER | Свести и проверить доставленную выручку по продавцам |

## Зависимости и запуск

Из корня репозитория запустить команды на отдельной учебной базе. Если схема уже создана и заполнена, достаточно последней команды.

~~~bash
createdb -U postgres marketplace
psql -X -U postgres -d marketplace -v ON_ERROR_STOP=1 -f lab01/lab01.sql -f lab02/lab02.sql -f lab03/lab03.sql
~~~

В скрипте ЛР2 этой ветки добавлен оператор `||` перед номером товара. PostgreSQL использует его для соединения строки названия с номером при вставке.

## Реализация по пунктам ТЗ

### 1. Карточка товара через INNER JOIN

**Требование.** Вывести товар вместе с названием продавца, категорией и остатком на складе.

~~~sql
SELECT p.id, p.title, s.name AS seller, c.name AS category, st.quantity
FROM products AS p
JOIN sellers AS s ON s.id = p.seller_id
JOIN categories AS c ON c.id = p.category_id
JOIN stock AS st ON st.product_id = p.id
ORDER BY p.id
LIMIT 15;
~~~

![Таблица результата SQL](screenshots/sql-01.png)

Показаны первые 8 строк из 15.

**Что происходит.** Запрос берёт товар из `products`. По ключам к нему присоединяются продавец, категория и строка складского остатка. Первичный ключ склада допускает один остаток на товар. Если складской строки нет, `INNER JOIN` исключает товар.

**Результат.** На данных ЛР2 остаток есть у каждого товара. Скрипт показывает первые 15 карточек в порядке идентификаторов.

### 2. Товары без отзывов через LEFT JOIN

**Требование.** Найти товары, для которых покупатели ещё не оставили отзыв.

~~~sql
CREATE OR REPLACE VIEW v_products_without_reviews AS
SELECT p.id AS product_id, p.title AS product_title,
       p.price AS product_price, s.name AS seller_name, c.name AS category_name
FROM products AS p
JOIN sellers AS s ON s.id = p.seller_id
JOIN categories AS c ON c.id = p.category_id
LEFT JOIN reviews AS r ON r.product_id = p.id
WHERE r.id IS NULL;
~~~

![Таблица проверки результата SQL](screenshots/sql-02.png)

Проверочная выборка из созданного представления. Показаны первые 8 строк из 700.

**Что происходит.** `LEFT JOIN` сохраняет товар даже при отсутствии связанного отзыва. Если отзыв не найден, `r.id` в результате равен `NULL`. У существующего отзыва первичный ключ всегда заполнен. На этом различии основан фильтр `WHERE r.id IS NULL`.

**Результат.** Представление содержит 700 строк. Скрипт выводит первые 15.

### 3. Статистика каталога по категориям

**Требование.** Посчитать число товаров и границы цен в каждой категории, включая пустые категории.

~~~sql
CREATE OR REPLACE VIEW v_category_stats AS
SELECT c.id AS category_id, c.name AS category_name, c.parent_id,
       COUNT(p.id) AS product_count, ROUND(AVG(p.price), 2) AS avg_price,
       MIN(p.price) AS min_price, MAX(p.price) AS max_price
FROM categories AS c
LEFT JOIN products AS p ON p.category_id = c.id
GROUP BY c.id;
~~~

![Таблица проверки результата SQL](screenshots/catalog.png)

Проверочная выборка из созданного представления.

**Что происходит.** После соединения по `category_id` строки группируются по идентификатору категории. Для пустой категории `LEFT JOIN` оставляет строку, где `p.id` равен `NULL`. `COUNT(p.id)` пропускает это значение и показывает ноль товаров. Средняя, минимальная и максимальная цены для такой категории равны `NULL`.

**Результат.** В сводке 10 категорий, по 120 товаров в каждой.

### 4. Порог выручки через HAVING

**Требование.** Отобрать продавцов с выручкой по оплаченным заказам выше 1 млн руб.

~~~sql
SELECT s.id, s.name, SUM(oi.quantity * oi.unit_price) AS revenue
FROM sellers AS s
JOIN products AS p ON p.seller_id = s.id
JOIN order_items AS oi ON oi.product_id = p.id
JOIN payments AS pay ON pay.order_id = oi.order_id AND pay.status = 'paid'
GROUP BY s.id
HAVING SUM(oi.quantity * oi.unit_price) > 1000000
ORDER BY revenue DESC, s.id;
~~~

![Таблица результата SQL](screenshots/sql-04.png)

**Что происходит.** Соединение с `payments` оставляет позиции, у которых платёж имеет статус `paid`. Сумма строится из количества и цены, зафиксированной в момент заказа. `HAVING` проверяет сумму уже после группировки по продавцу.

**Результат.** Вывод отсортирован от большей выручки к меньшей. Суммы меняются при повторной генерации цен.

### 5. Скалярный подзапрос

**Требование.** Показать товары, цена которых выше средней по всему каталогу.

~~~sql
SELECT id, title, price
FROM products
WHERE price > (SELECT AVG(price) FROM products)
ORDER BY price DESC, id
LIMIT 15;
~~~

![Таблица результата SQL](screenshots/sql-05.png)

Показаны первые 8 строк из 15.

**Что происходит.** `AVG(price)` без группировки возвращает единственное число. Внешний запрос сравнивает с ним цену каждой строки и сортирует подходящие товары по убыванию цены.

**Результат.** Вывод содержит до 15 наиболее дорогих товаров, прошедших фильтр.

### 6. Подзапрос с IN

**Требование.** Найти продавцов товаров в категории «Книги» и в её непосредственных подкатегориях.

~~~sql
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
~~~

![Таблица результата SQL](screenshots/sql-06.png)

**Что происходит.** Подзапрос получает идентификаторы продавцов каталога. Повторное соединение с `categories` позволяет проверить имя родительской категории. `IN` проверяет принадлежность продавца множеству, поэтому несколько подходящих товаров не дают повторов.

**Результат.** На данных ЛР2 подходят продавцы №2 и №6, связанные с «Книгами» и «Художественной литературой».

### 7. Коррелированный EXISTS

**Требование.** Получить категории, в которых хотя бы один активный товар стоит дешевле 5000 руб.

~~~sql
SELECT c.id, c.name
FROM categories AS c
WHERE EXISTS (
    SELECT 1 FROM products AS p
    WHERE p.category_id = c.id AND p.is_active AND p.price < 5000
)
ORDER BY c.id;
~~~

![Таблица результата SQL](screenshots/sql-07.png)

**Что происходит.** В подзапрос передаётся идентификатор текущей категории `c.id`. `EXISTS` проверяет, нашлась ли хотя бы одна строка, удовлетворяющая цене и признаку активности.

**Результат.** Категория выводится один раз. Состав результата зависит от сгенерированных цен.

### 8. Два CTE для продаж и отзывов

**Требование.** Показать пять продавцов с наибольшей выручкой и добавить статистику отзывов.

~~~sql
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
~~~

![Таблица результата SQL](screenshots/sql-08.png)

**Что происходит.** Если сразу соединить позиции продаж с отзывами, одна продажа повторится для каждого отзыва о товаре. Поэтому сначала считаю продажи и оценки в двух отдельных CTE. Каждый даёт максимум одну строку на продавца. `LEFT JOIN` сохраняет продажи продавца без отзывов, а `COALESCE` показывает для него ноль отзывов.

**Результат.** В одной строке видны выручка, число проданных позиций, средняя оценка и количество отзывов.

### 9. Дерево категорий через рекурсивный CTE

**Требование.** Для каждой категории вывести глубину и полный путь от корня.

~~~sql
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
~~~

![Таблица результата SQL](screenshots/tree-revenue.png)

**Что происходит.** Начальная часть выбирает категории с пустым `parent_id`. Рекурсивная часть присоединяет потомков текущего уровня, дописывает имя к пути и увеличивает глубину. Итерации завершаются, когда в дереве больше нет потомков.

**Результат.** Получено 10 путей. Пример дочернего пути глубины 2 — «Электроника / Смартфоны».

### 10. Представление о доставленной выручке

**Требование.** Сохранить отчёт по всем продавцам, включая тех, у кого нет доставленных продаж.

~~~sql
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
~~~

![Таблица проверки результата SQL](screenshots/sql-10.png)

Проверочная выборка из созданного представления.

**Что происходит.** Условие `o.status = 'delivered'` находится в `ON`, чтобы сохранить продавца в результате. Позиция недоставленного заказа при этом остаётся в соединении с пустым `o.id`. `FILTER` исключает такую позицию из выручки, а `COUNT(DISTINCT o.id)` считает заказ один раз для каждого продавца.

**Результат.** В представлении 10 строк. Независимый контрольный запрос начинает выборку с доставленных заказов и даёт `revenue_matches = true` у всех продавцов.

## Результаты и проверка

| Проверка | Результат |
| --- | --- |
| Каталог | 1200 товаров, по 120 в каждой из 10 категорий |
| Товары без отзывов | 700, или 58,3% каталога |
| Дерево категорий | 10 строк, 5 корневых и 5 дочерних по данным ЛР2 |
| Сверка доставленной выручки с отдельным запросом | `revenue_matches = true` у всех 10 продавцов |

Денежные итоги зависят от цен, сгенерированных при заполнении. Для сверки представления отдельный запрос начинает выборку с доставленных заказов и сопоставляет сумму для каждого продавца.

## Файлы

- [lab03.sql](lab03.sql)
