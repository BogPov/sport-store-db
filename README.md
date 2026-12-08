# sport-store-db

База данных офлайн-магазина спорттоваров на PostgreSQL 16: схема, роли, представления, функции, триггеры, процедуры, курсоры, временные таблицы, транзакции, отчёты и тестовый прогон.

## Структура

| Путь | Этапы | Что внутри |
|---|---|---|
| `init/01_schema.sql` | — | исходные таблицы |
| `init/02_roles.sql` | 1–3 | роли `admin_bd`, `seller`, `analyst`, права, отзыв прав у `PUBLIC` |
| `init/03_views.sql` | 4–9 | представления |
| `init/04_functions.sql` | 10–15 | табличные функции |
| `init/05_triggers.sql` | 16–21 | триггеры |
| `init/06_procedures.sql` | 22–27 | хранимые процедуры |
| `init/07_cursors.sql` | 28–30 | процедуры с курсорами |
| `init/08_temp_tables.sql` | 31–36 | временные таблицы, staging, материализованное представление |
| `init/09_safe_sale.sql` | 42 | продажа с `SAVEPOINT` для каждой позиции |
| `init/10_seed.sql` | 50 | тестовые данные: 16 товаров, 8 клиентов, 5 сотрудников, 60 продаж за сентябрь–ноябрь 2026 |
| `demo/37…41_*.sql` | 37–41 | сценарии конкурентного доступа для двух сессий |
| `reports/monthly_reports.sql` | 43–49 | отчёты по месяцам |
| `tests/run_tests.sql` | 51–52 | тестовый прогон и проверка прав ролей |
| `tests/test_output.txt` | — | результат эталонного прогона |

Вспомогательные таблицы, которых нет в исходной схеме: `bonus_ledger`, `product_price_audit`, `stock_receipts`, `supplier_orders`, `employee_bonus`, `staging_sales_import`. Исходные таблицы не менялись, только их владельцем стала роль `admin_bd`.

## Запуск

На пустой базе, от суперпользователя:

```bash
createdb -U postgres sport_store
for f in init/*.sql; do psql -U postgres -d sport_store -v ON_ERROR_STOP=1 -f "$f"; done
psql -U postgres -d sport_store -f tests/run_tests.sql
```

Папку `init/` можно подключить в Docker как `/docker-entrypoint-initdb.d`: файлы выполнятся по порядку имён.

Тест меняет данные, поэтому повторный прогон нужно делать на заново созданной базе.

Сценарии из `demo/` выполняются вручную в двух окнах `psql`: блоки `[S]` — подготовка, `[A1]`, `[B1]`, `[A2]`… — по порядку в сессиях A и B.

## Роли

| Роль | Пароль | Доступ |
|---|---|---|
| `admin_bd` | `Admin_bd#2026` | владелец объектов, полный DDL и DML |
| `seller` | `Seller#2026` | `SELECT/INSERT/UPDATE` на `sales`, `sale_items`, `customers`, `inventory`; `SELECT` на `products`, `employees`; процедуры продажи |
| `analyst` | `Analyst#2026` | только `SELECT` на представления и `EXECUTE` на аналитические функции |

Пароли учебные, в рабочей среде их нужно заменить.
