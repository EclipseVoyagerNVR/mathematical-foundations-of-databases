# Лабораторная работа №4. Оконные функции

> [К оглавлению](https://github.com/EclipseVoyagerNVR/mathematical-foundations-of-databases/blob/main/README.md)

## Цель лабораторной работы

Ранжировать товары внутри категорий, вычислять показатели по дням и находить долю продавца в выручке категории с помощью `OVER`.

## Техническое задание и реализация

| Раздел | Задача | Реализация |
| --- | --- | --- |
| 1 | Подготовка данных | 1000 исходных заказов распределены по 120 дням с 1 января 2026 года. Продавцы распределены независимо от категорий |
| 2 | Сравнить способы ранжирования | `ROW_NUMBER`, `RANK`, `DENSE_RANK` с разделом по категории |
| 3 | Выбрать топ-3 в каждой категории | `ROW_NUMBER` внутри CTE и фильтр `position <= 3` |
| 4 | Вычислить динамику выручки | Нарастающий итог, скользящее среднее, `LAG` и `LEAD` |
| 5 | Найти вклад продавцов | `SUM(revenue) OVER (PARTITION BY category_id)` |
| 6 | Сравнить оконный и групповой запросы | Два `EXCEPT` проверяют совпадение строк и значений средней цены |

## Зависимости и запуск

После ЛР1–3 выполнить из корня репозитория в той же учебной базе.

~~~bash
psql -X -U postgres -d marketplace -v ON_ERROR_STOP=1 -f lab04/lab04.sql
~~~

В ЛР2 продавец был жёстко связан с категорией. Чтобы сравнить доли продавцов и увидеть динамику продаж, я распределяю исходные заказы по датам и переназначаю продавцов товаров. Дни считаются в UTC. В выручку входят позиции заказов со статусами `paid` и `delivered`.

Если базы ещё нет, создать её и последовательно запустить сценарии этой ветки из корня репозитория.

~~~bash
createdb -U postgres marketplace
psql -X -U postgres -d marketplace -v ON_ERROR_STOP=1 -f lab01/lab01.sql -f lab02/lab02.sql -f lab03/lab03.sql -f lab04/lab04.sql
~~~

## Реализация по пунктам ТЗ

### 1. Подготовка данных для окон

**Требование.** Распределить заказы по датам и обеспечить присутствие разных продавцов внутри категорий.

~~~sql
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
~~~

![Таблица результата SQL](screenshots/sql-01.png)

**Что происходит.** Остаток от деления `id - 1` на 120 задаёт сдвиг в днях. Номер продавца теперь зависит и от номера товара, и от его группы из десяти товаров. Поэтому внутри одной категории появляются разные продавцы. Сами категории и позиции заказов сохраняются.

**Результат.** 1000 заказов занимают 120 календарных дней, с 1 января по 30 апреля 2026 года.

### 2. Нумерация и ранги при равных ценах

**Требование.** Сравнить `ROW_NUMBER`, `RANK` и `DENSE_RANK` внутри каждой категории.

~~~sql
SELECT id, title, category_id, price,
       ROW_NUMBER() OVER (PARTITION BY category_id ORDER BY price DESC, id) AS row_num,
       RANK() OVER price_order AS price_rank,
       DENSE_RANK() OVER price_order AS dense_price_rank
FROM products
WINDOW price_order AS (PARTITION BY category_id ORDER BY price DESC)
ORDER BY category_id, row_num
LIMIT 30;
~~~

![Таблица результата SQL](screenshots/sql-02.png)

Показаны первые 8 строк из 30.

**Что происходит.** `PARTITION BY` начинает новую нумерацию для каждой категории. `ROW_NUMBER` использует цену и идентификатор, поэтому каждой строке назначается отдельное место. `RANK` и `DENSE_RANK` сравнивают только цены, поэтому одинаковые цены делят ранг.

**Результат.** При ценах 900, 900 и 700 ранги будут 1, 1, 3 у `RANK` и 1, 1, 2 у `DENSE_RANK`.

### 3. Топ-3 товара по цене

**Требование.** Вернуть по три самых дорогих товара из каждой категории.

~~~sql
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
~~~

![Таблица результата SQL](screenshots/ranking.png)

Показаны первые 8 строк из 30.

**Что происходит.** Внутренний запрос сначала присваивает номера всем товарам. Затем внешний запрос фильтрует результат по `position <= 3`. При одинаковой цене меньший идентификатор получает более раннее место.

**Результат.** По три строки в каждой из 10 категорий, всего 30.

### 4. Нарастающий итог, скользящее среднее и соседние дни

**Требование.** Посчитать дневную выручку и сравнить её с соседними значениями ряда.

~~~sql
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
~~~

![Таблица результата SQL](screenshots/daily-sales.png)

Показаны первые 8 строк из 120.

**Что происходит.** Вначале позиции заказов группируются по календарным дням UTC. `generate_series` создаёт все даты между первой и последней, а `LEFT JOIN` заполняет пропуски нулевой выручкой. Нарастающий итог суммирует строки от начала ряда. Для скользящего среднего берутся текущий день и до шести предыдущих. `LAG` даёт выручку предыдущего дня, `LEAD` — следующего. Если предыдущая выручка равна нулю, процентное изменение остаётся `NULL`.

**Результат.** Ряд содержит 120 дат. Нарастающий итог не уменьшается. У первого дня нет предыдущей выручки, у последнего — следующей.

### 5. Доля продавца внутри категории

**Требование.** Рассчитать процент выручки каждого продавца и проверить сумму долей.

~~~sql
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
~~~

![Таблица результата SQL](screenshots/sql-05.png)

Показаны первые 8 строк из 100.

**Что происходит.** Сначала группирую продажи по паре «категория и продавец». Затем оконная сумма добавляет к каждой строке общий оборот её категории. Делю выручку продавца на этот общий оборот и получаю долю. Для контроля доли складываются до округления отображаемых процентов.

**Результат.** Сумма долей по каждой категории равна 100% с точностью вывода.

### 6. Оконная агрегация и GROUP BY

**Требование.** Двумя способами найти товары дороже средней цены своей категории и сравнить результаты.

~~~sql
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
~~~

![Таблица результата SQL](screenshots/sql-06.png)

**Что происходит.** Оконная средняя добавляется к каждой строке товара. Групповая средняя формирует отдельную сводку из одной строки на категорию, поэтому она присоединяется к каталогу. Два `EXCEPT` сравнивают содержимое выборок в обе стороны.

**Результат.** На наборе с фиксированным `setseed(0.42)` оба способа дали 616 строк. Два `EXCEPT` вернули пустые результаты, поэтому `results_match` равен `true`.

## Результаты и проверка

| Проверка | Результат на данных итоговой сборки |
| --- | --- |
| Заказы и даты | 1000 заказов, 120 дней |
| Топ-3 | 30 строк для 10 категорий |
| Нарастающий итог | `running_total_ok = true` со второго дня |
| Доли продавцов | По 100% на каждую из 10 категорий |
| Товары дороже средней цены по категории | 616 строк обоими способами, `results_match = true` |

При самостоятельном заполнении ЛР2 число товаров дороже средней меняется вместе с ценами. Контроль совпадения двух способов должен возвращать `true`.

## Файлы

- [lab04.sql](lab04.sql)
