-- ============================================================================
-- Сотрудники: премии по KPI
-- Новая таблица: employee_bonus — начисленные премии по месяцам.
-- Правило премии (fn_kpi_bonus) одно для предварительного расчёта
-- (proc_kpi_before_bonus_temp) и для начисления (proc_pay_bonus).
-- ============================================================================
SET ROLE admin_bd;

-- Премии сотрудников по итогам месяца
CREATE TABLE IF NOT EXISTS employee_bonus (
    employee_id   INT NOT NULL REFERENCES employees(employee_id),
    bonus_month   DATE NOT NULL CHECK (bonus_month = date_trunc('month', bonus_month)::date),
    checks_count  INT NOT NULL,
    revenue       DECIMAL(12,2) NOT NULL,
    bonus_amount  DECIMAL(12,2) NOT NULL CHECK (bonus_amount >= 0),
    calculated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY (employee_id, bonus_month)
);
COMMENT ON TABLE employee_bonus IS 'Начисленные премии сотрудников по месяцам';

-- Формула премии в одном месте: используется в proc_pay_bonus и
-- proc_kpi_before_bonus_temp.
-- 3 % от выручки за месяц и ещё 2000 ₽ лучшему по выручке сотруднику.
CREATE OR REPLACE FUNCTION fn_kpi_bonus(revenue numeric, is_best boolean)
RETURNS numeric
LANGUAGE sql IMMUTABLE
AS $$
    SELECT round(COALESCE(revenue, 0) * 0.03, 2)
           + CASE WHEN is_best THEN 2000 ELSE 0 END;
$$;
COMMENT ON FUNCTION fn_kpi_bonus(numeric, boolean) IS
    'Премия по KPI: 3 % выручки + 2000 ₽ лучшему сотруднику месяца';


-- ============================================================================
-- proc_kpi_before_bonus_temp(month date) — KPI перед начислением премии
-- Параметры: month — любая дата нужного месяца.
-- Результат: tmp_kpi_before_bonus — по каждому сотруднику: чеки, выручка,
--            средний чек, место по выручке, расчётная премия (fn_kpi_bonus)
--            и уже начисленная премия из employee_bonus. Таблицу удобно
--            проверить перед вызовом proc_pay_bonus.
-- ============================================================================
CREATE OR REPLACE PROCEDURE proc_kpi_before_bonus_temp(month date)
LANGUAGE plpgsql
AS $$
DECLARE
    v_from date := date_trunc('month', month)::date;
    v_to   date := (date_trunc('month', month) + interval '1 month')::date;
    v_rows int;
BEGIN
    DROP TABLE IF EXISTS tmp_kpi_before_bonus;

    CREATE TEMP TABLE tmp_kpi_before_bonus AS
    WITH kpi AS (
        SELECT e.employee_id,
               e.full_name,
               count(s.sale_id)                           AS checks_count,
               COALESCE(sum(s.total_amount), 0)           AS revenue,
               COALESCE(round(avg(s.total_amount), 2), 0) AS avg_check
        FROM employees e
        LEFT JOIN sales s
               ON s.employee_id = e.employee_id
              AND s.sale_date >= v_from AND s.sale_date < v_to
        GROUP BY e.employee_id, e.full_name
    ), ranked AS (
        SELECT k.*, rank() OVER (ORDER BY k.revenue DESC) AS revenue_rank
        FROM kpi k
    )
    SELECT v_from AS bonus_month,
           r.*,
           CASE WHEN r.checks_count > 0
                THEN fn_kpi_bonus(r.revenue, r.revenue_rank = 1) ELSE 0 END AS projected_bonus,
           eb.bonus_amount AS already_paid
    FROM ranked r
    LEFT JOIN employee_bonus eb
           ON eb.employee_id = r.employee_id AND eb.bonus_month = v_from
    ORDER BY r.revenue_rank, r.employee_id;

    GET DIAGNOSTICS v_rows = ROW_COUNT;
    RAISE NOTICE 'tmp_kpi_before_bonus за %: % сотрудников', to_char(v_from, 'MM.YYYY'), v_rows;
END;
$$;

COMMENT ON PROCEDURE proc_kpi_before_bonus_temp(date) IS
    'Создаёт временную таблицу tmp_kpi_before_bonus с KPI и расчётной премией';


-- ============================================================================
-- proc_pay_bonus(month date) — начисление премии по KPI
-- Параметры: month — любая дата нужного месяца (берётся его первое число).
-- Действие: для каждого сотрудника с продажами за месяц считает число чеков,
--           выручку и премию fn_kpi_bonus и записывает в employee_bonus.
--           Повторный вызов за тот же месяц пересчитывает премию.
-- ============================================================================
CREATE OR REPLACE PROCEDURE proc_pay_bonus(month date)
LANGUAGE plpgsql
AS $$
DECLARE
    v_from  date := date_trunc('month', month)::date;
    v_to    date := (date_trunc('month', month) + interval '1 month')::date;
    v_rows  int;
    v_total numeric;
BEGIN
    IF month IS NULL THEN
        RAISE EXCEPTION 'Не указан месяц';
    END IF;

    WITH kpi AS (
        SELECT s.employee_id,
               count(*)            AS checks_count,
               sum(s.total_amount) AS revenue
        FROM sales s
        WHERE s.sale_date >= v_from AND s.sale_date < v_to
        GROUP BY s.employee_id
    ), ranked AS (
        SELECT k.*, rank() OVER (ORDER BY k.revenue DESC) AS rnk
        FROM kpi k
    )
    INSERT INTO employee_bonus AS eb (employee_id, bonus_month, checks_count, revenue, bonus_amount)
    SELECT r.employee_id, v_from, r.checks_count, r.revenue, fn_kpi_bonus(r.revenue, r.rnk = 1)
    FROM ranked r
    ON CONFLICT (employee_id, bonus_month) DO UPDATE
        SET checks_count  = EXCLUDED.checks_count,
            revenue       = EXCLUDED.revenue,
            bonus_amount  = EXCLUDED.bonus_amount,
            calculated_at = now();

    GET DIAGNOSTICS v_rows = ROW_COUNT;

    SELECT COALESCE(sum(eb.bonus_amount), 0) INTO v_total
    FROM employee_bonus eb
    WHERE eb.bonus_month = v_from;

    RAISE NOTICE 'Премии за % начислены: сотрудников %, сумма % ₽',
                 to_char(v_from, 'MM.YYYY'), v_rows, v_total;
END;
$$;

COMMENT ON PROCEDURE proc_pay_bonus(date) IS
    'Начисляет премии сотрудникам за месяц по выручке (fn_kpi_bonus)';


REVOKE ALL ON FUNCTION fn_kpi_bonus(numeric, boolean) FROM PUBLIC;
REVOKE ALL ON PROCEDURE proc_kpi_before_bonus_temp(date),
                        proc_pay_bonus(date)
FROM PUBLIC;

RESET ROLE;
