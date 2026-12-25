# Лабораторная работа №5. Транзакции и PL/pgSQL

> [К оглавлению](https://github.com/EclipseVoyagerNVR/mathematical-foundations-of-databases/blob/main/README.md)

## Цель

Защитить оформление заказа от частичной записи и конкурентного списания остатков. Автоматизировать аудит цен и поддержку рейтинга товара.

## Техническое задание и реализация

| Задача | Реализация |
| --- | --- |
| Показать действие COMMIT и ROLLBACK | Демонстрация на временной таблице остатков |
| Создать заказ атомарно | `place_order(user_id, address_id, product_ids, quantities)` возвращает ID заказа |
| Рассчитать выручку за период | `seller_revenue(seller_id, from, to)` суммирует позиции заказов со статусами `paid` и `delivered` |
| Сохранять историю цены | `trg_products_price_audit` пишет в `product_price_audit` товар, старую и новую цену, пользователя и время |
| Поддерживать рейтинг | `trg_refresh_product_rating` пересчитывает среднюю оценку после вставки, изменения, переноса или удаления отзыва |

## Зависимости и запуск

После ЛР1–4 выполнить из корня репозитория.

~~~bash
psql -X -U postgres -d marketplace -v ON_ERROR_STOP=1 -f lab05/lab05.sql
~~~

Если базы ещё нет, создать её и последовательно запустить сценарии этой ветки из корня репозитория.

~~~bash
createdb -U postgres marketplace
psql -X -U postgres -d marketplace -v ON_ERROR_STOP=1 -f lab01/lab01.sql -f lab02/lab02.sql -f lab03/lab03.sql -f lab04/lab04.sql -f lab05/lab05.sql
~~~

## Реализация по пунктам ТЗ

### 1. Фиксация и откат транзакции

**Требование.** На одинаковых начальных данных показать, как COMMIT и ROLLBACK влияют на остатки.

~~~sql
BEGIN;
CREATE TEMP TABLE stock_transaction_demo AS
SELECT product_id, 10 AS quantity FROM stock WHERE product_id IN (1, 2);
UPDATE stock_transaction_demo SET quantity = quantity - 2 WHERE product_id = 1;
COMMIT;

BEGIN;
UPDATE stock_transaction_demo SET quantity = quantity - 2 WHERE product_id = 2;
ROLLBACK;

SELECT * FROM stock_transaction_demo ORDER BY product_id;
~~~

![Таблица результата SQL](screenshots/sql-01.png)

**Что происходит.** Временная таблица получает идентификаторы двух товаров и одинаковый начальный остаток 10. Изменения выполняются в двух транзакциях. Первая фиксирует уменьшение остатка товара №1, вторая отменяет уменьшение остатка товара №2.

**Результат.** После обеих транзакций у первого товара остаётся 8 единиц, у второго — 10. Рабочий склад в этой демонстрации не меняется.

### 2. Валидация заказа и блокировки

**Требование.** Принимать только корректные позиции, проверить адрес и исключить одновременное списание одного остатка.

~~~sql
    IF COALESCE(array_ndims(p_product_ids), 0) <> 1
        OR COALESCE(array_ndims(p_quantities), 0) <> 1
        OR cardinality(p_product_ids) <> cardinality(p_quantities) THEN
        RAISE EXCEPTION 'Укажите непустые одномерные массивы одинаковой длины'
            USING ERRCODE = 'invalid_parameter_value';
    END IF;

    IF EXISTS (
        SELECT 1 FROM unnest(p_product_ids, p_quantities) AS i(product_id, quantity)
        WHERE i.product_id IS NULL OR i.quantity IS NULL OR i.quantity <= 0
    ) OR cardinality(p_product_ids) <> (
        SELECT COUNT(DISTINCT id) FROM unnest(p_product_ids) AS ids(id)
    ) THEN
        RAISE EXCEPTION 'Позиции должны содержать разные товары и положительные количества'
            USING ERRCODE = 'invalid_parameter_value';
    END IF;

    -- FOR SHARE защищает принадлежность адреса до записи заказа.
    PERFORM 1 FROM addresses WHERE id = p_address_id AND user_id = p_user_id FOR SHARE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Адрес % не принадлежит пользователю %', p_address_id, p_user_id
            USING ERRCODE = 'invalid_parameter_value';
    END IF;

    -- Единый порядок блокировок для параллельных оформлений заказа.
    FOR item IN
        SELECT * FROM unnest(p_product_ids, p_quantities) AS i(product_id, quantity)
        ORDER BY product_id
    LOOP
        PERFORM 1 FROM products WHERE id = item.product_id AND is_active FOR SHARE;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'Товар % отсутствует или неактивен', item.product_id
                USING ERRCODE = 'check_violation';
        END IF;

        SELECT quantity INTO available
        FROM stock
        WHERE product_id = item.product_id
        FOR UPDATE;

        IF NOT FOUND OR available < item.quantity THEN
            RAISE EXCEPTION 'Недостаточно товара %: доступно %, требуется %',
                item.product_id, COALESCE(available, 0), item.quantity
                USING ERRCODE = 'check_violation';
        END IF;
    END LOOP;
~~~

![Таблица проверки результата SQL](screenshots/sql-02.png)

Проверочный вызов `place_order`: при нехватке товара отказ подтверждён, число заказов и остатки не изменились.

**Что происходит.** `unnest` сопоставляет товары с количествами. Проверяются размерность, длина массивов, пустые значения, дубликаты и положительность количеств. Адрес и активные товары читаются с `FOR SHARE`. Строки склада блокируются через `FOR UPDATE` в одинаковом порядке по идентификатору товара. Вторая транзакция, претендующая на тот же остаток, ждёт снятия блокировки и проверяет доступное количество после ожидания в обычном режиме `READ COMMITTED`.

**Результат.** Некорректный адрес или параметры дают `invalid_parameter_value`. Неактивный товар и нехватка остатка дают `check_violation`.

### 3. Атомарная запись и проверка отказа

**Требование.** Создать заказ и все позиции, сохранить цену на момент покупки и списать склад в одной операции.

~~~sql
    INSERT INTO orders (user_id, address_id, status)
    VALUES (p_user_id, p_address_id, 'new')
    RETURNING id INTO order_id_created;

    INSERT INTO order_items (order_id, product_id, quantity, unit_price)
    SELECT order_id_created, p.id, i.quantity, p.price
    FROM unnest(p_product_ids, p_quantities) AS i(product_id, quantity)
    JOIN products AS p ON p.id = i.product_id;

    UPDATE stock AS s
    SET quantity = s.quantity - i.quantity, updated_at = statement_timestamp()
    FROM unnest(p_product_ids, p_quantities) AS i(product_id, quantity)
    WHERE s.product_id = i.product_id;

    RETURN order_id_created;
~~~

![Таблица проверки результата SQL](screenshots/orders.png)

Проверочный вызов `place_order`: две позиции нового заказа и остаток после списания.

**Что происходит.** После проверки всех позиций `RETURNING` возвращает ID нового заказа. Этот ID используется во всех строках `order_items`, а затем одним обновлением списываются остатки запрошенных товаров. Функция работает в транзакции вызывающей стороны. В проверочном `DO` после успешного заказа вызывается второй заказ, у которого не хватает товара во второй позиции. Обработчик ловит именно `check_violation`, после чего сравниваются число заказов и оба остатка.

**Результат.** Первый вызов создаёт две позиции и меняет остатки с 10 и 10 на 8 и 7. После отказа число заказов и остатки 8 и 7 сохраняются. Общий `ROLLBACK` отменяет демонстрационные изменения.

### 4. Выручка продавца за период

**Требование.** Суммировать продажи по одному продавцу за включительный диапазон дат.

~~~sql
    IF p_from IS NULL OR p_to IS NULL OR p_from > p_to THEN
        RAISE EXCEPTION 'Некорректный диапазон дат'
            USING ERRCODE = 'invalid_parameter_value';
    END IF;

    SELECT COALESCE(SUM(oi.quantity * oi.unit_price), 0) INTO revenue
    FROM orders AS o
    JOIN order_items AS oi ON oi.order_id = o.id
    JOIN products AS p ON p.id = oi.product_id
    WHERE p.seller_id = p_seller_id
      AND o.status IN ('paid', 'delivered')
      AND o.created_at >= (p_from::timestamp AT TIME ZONE 'UTC')
      AND o.created_at < ((p_to + 1)::timestamp AT TIME ZONE 'UTC');
~~~

![Таблица проверки результата SQL](screenshots/sql-04.png)

Результат вызова `seller_revenue` за период из отчёта.

**Что происходит.** Первая дата включается начиная с полуночи UTC. Последняя дата включается полностью благодаря строгому условию «раньше полуночи следующего дня». Расчёт берёт историческую цену позиции и статусы заказа `paid` и `delivered`. При отсутствии продаж `COALESCE` возвращает ноль.

**Результат.** При заполнении итоговой сборки за январь–апрель 2026 года выручка продавца №1 составила 8 123 620,53 руб.

### 5. Аудит изменения цены

**Требование.** Сохранить прежнюю и новую цену, автора и время обновления.

~~~sql
CREATE OR REPLACE FUNCTION log_product_price_change()
RETURNS trigger
LANGUAGE plpgsql
SET search_path FROM CURRENT
AS $$
BEGIN
    INSERT INTO product_price_audit (product_id, old_price, new_price)
    VALUES (NEW.id, OLD.price, NEW.price);
    RETURN NULL;
END;
$$;

CREATE OR REPLACE TRIGGER trg_products_price_audit
AFTER UPDATE OF price ON products
FOR EACH ROW
WHEN (OLD.price IS DISTINCT FROM NEW.price)
EXECUTE FUNCTION log_product_price_change();
~~~

![Таблица проверки результата SQL](screenshots/sql-05.png)

Проверка триггера: изменение цены добавило строку в журнал, повторное присваивание той же цены пропущено.

**Что происходит.** Триггер `AFTER UPDATE OF price` запускается после изменения строки. `WHEN` сравнивает фактические значения `OLD.price` и `NEW.price`, поэтому присваивание той же цены пропускается даже при наличии `price` в `SET`. Пользователь и время в журнале берутся из значений по умолчанию.

**Результат.** Повышение цены на 100 руб. даёт одну запись. Следующее обновление названия с присваиванием прежней цены новых записей не даёт.

### 6. Пересчёт среднего рейтинга

**Требование.** Обновлять рейтинг после вставки, изменения, переноса или удаления отзыва.

~~~sql
CREATE OR REPLACE FUNCTION refresh_product_rating()
RETURNS trigger
LANGUAGE plpgsql
SET search_path FROM CURRENT
AS $$
DECLARE
    product_ids bigint[];
BEGIN
    IF TG_OP = 'INSERT' THEN
        product_ids := ARRAY[NEW.product_id];
    ELSIF TG_OP = 'DELETE' THEN
        product_ids := ARRAY[OLD.product_id];
    ELSE
        product_ids := ARRAY[OLD.product_id, NEW.product_id];
    END IF;

    -- Сериализуем пересчёт для каждого товара. Блокировка совместима
    -- с KEY SHARE, который берёт проверка внешнего ключа отзыва.
    PERFORM 1 FROM products WHERE id = ANY(product_ids) ORDER BY id FOR NO KEY UPDATE;

    UPDATE products AS p
    SET rating = COALESCE((
        SELECT ROUND(AVG(r.score), 2) FROM reviews AS r WHERE r.product_id = p.id
    ), 0)
    WHERE p.id = ANY(product_ids);

    RETURN NULL;
END;
$$;

CREATE OR REPLACE TRIGGER trg_refresh_product_rating
AFTER INSERT OR UPDATE OF score, product_id OR DELETE ON reviews
FOR EACH ROW
EXECUTE FUNCTION refresh_product_rating();
~~~

![Таблица проверки результата SQL](screenshots/triggers.png)

Изменение рейтинга после вставки, редактирования и удаления отзывов.

**Что происходит.** Для вставки берётся товар из `NEW`, для удаления — из `OLD`. При обновлении берутся оба идентификатора. Блокировки строк товаров сериализуют пересчёт, а средняя оценка округляется до двух знаков. Товар без отзывов получает ноль. Перед установкой триггера скрипт также заполняет рейтинг по уже существующим отзывам.

**Результат.** В проверке товар проходит значения 0 → 5 → 4 → 4,50 → 0. При переносе оценки 5 на другой товар исходный рейтинг становится 4, а новый — 5. Итоговый контроль показывает `rating_mismatches = 0`.

## Результаты и проверка

| Сценарий | Результат |
| --- | --- |
| Списание с COMMIT во временной таблице | 10 → 8 |
| Списание с ROLLBACK во временной таблице | 10 → 10 |
| Заказ из двух позиций | Остатки 10 и 10 → 8 и 7 |
| Нехватка второй позиции | Ошибка, количество заказов и оба остатка совпадают со значениями до вызова |
| Выручка продавца 1 за 1 января — 30 апреля 2026 года, при заполнении ЛР7 | 8 123 620,53 руб. |
| Смена цены, затем обновление названия при прежней цене | В журнале появилась одна запись |
| Добавление, изменение и удаление отзывов | Рейтинг 0 → 5 → 4 → 4,50 → 0; отдельно проверен перенос |
| Сверка всех рейтингов после отката демонстрации | `rating_mismatches = 0` |

Проверка рабочих таблиц завершается `ROLLBACK`. PostgreSQL сохраняет пропуски в последовательностях, в том числе после отката демонстрационного заказа.

## Файлы

- [lab05.sql](lab05.sql)
