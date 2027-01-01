-- Database: PostgreSQL
-- Author: Vivek Davadkar
-- Project: Animall Review Report
-- Purpose: SQL logic behind the main numbers for business questions from Q1 to Q3
--
-- Tables:
--   users_clean
--   events_clean
--   payments_clean
--   paywall_test_clean
--   marketing_spend
--
-- Business questions:
--   Q1: Where are users dropping off, and how does conversion vary by time/segment?
--   Q2: Which marketing channels are efficient, and what happened during the Meta spend spike?
--   Q3: Which paywall variant performs better on conversion and revenue?
--
-- Notes:
--   1. Payment timestamps are converted from UTC to IST.
--   2. Internal users are excluded from user-based analysis.
--   3. A complete 7-day window means signup/assignment happened on or before
--      2026-12-02 23:59:59 IST, assuming the export ends on 2026-12-09 23:59:59 IST.
--   4. Successful payments count as revenue. Refunded payments count as paid
--      for conversion in the overall user summary, matching the original logic.
--   5. Read each section independently after running the base views.

-- ============================================================
-- 0. PREPARE REUSABLE DATA
-- ============================================================

DROP VIEW IF EXISTS user_payment_summary;
DROP VIEW IF EXISTS base_payments;
DROP VIEW IF EXISTS base_users;

-- One row per non-internal user, with cleaned fields and date helpers.
CREATE TEMP VIEW base_users AS
SELECT
    user_id,
    signup_at::timestamp AS signup_at_ist,
    DATE_TRUNC('week', signup_at::timestamp)::date AS signup_week,
    TO_CHAR(signup_at::timestamp, 'YYYY-MM') AS signup_month,
    COALESCE(NULLIF(TRIM(state), ''), 'Unknown') AS state,
    LOWER(TRIM(device_ram_tier)) AS device_ram_tier,
    LOWER(TRIM(acquisition_channel)) AS acquisition_channel,
    campaign_id,
    CASE
        WHEN signup_at::timestamp <= TIMESTAMP '2026-12-02 23:59:59'
        THEN 1 ELSE 0
    END AS eligible_7d
FROM users_clean
WHERE COALESCE(is_internal, 0) = 0;

-- One row per payment, with the payment timestamp converted from UTC to IST.
CREATE TEMP VIEW base_payments AS
SELECT
    payment_id,
    user_id,
    created_at_utc::timestamp + INTERVAL '5 hours 30 minutes' AS paid_at_ist,
    LOWER(TRIM(plan)) AS plan,
    amount_inr::numeric AS amount_inr,
    LOWER(TRIM(status)) AS status
FROM payments_clean;

-- One row per user summarising all their payments.
CREATE TEMP VIEW user_payment_summary AS
SELECT
    user_id,
    MAX(CASE
        WHEN status IN ('success', 'refunded') THEN 1 ELSE 0
    END) AS paid_ever,
    MIN(CASE
        WHEN status IN ('success', 'refunded') THEN paid_at_ist
    END) AS first_paid_at_ist,
    SUM(CASE
        WHEN status = 'success' THEN amount_inr ELSE 0
    END) AS revenue_ever_inr
FROM base_payments
GROUP BY user_id;


-- ============================================================
-- Q1. CONVERSION: FUNNEL, TRENDS AND SEGMENTS
-- Business question: Where do users drop off, and how does
-- 7-day conversion change across months, weeks and segments?
-- ============================================================

-- Q1A. USER FUNNEL
-- Counts each user once at each stage.
-- This is an "ever performed the event" funnel, not a time-ordered funnel.

WITH event_flags AS (
    SELECT
        user_id,
        MAX(CASE WHEN event_name = 'view_listing' THEN 1 ELSE 0 END) AS viewed_listing,
        MAX(CASE WHEN event_name = 'contact_seller' THEN 1 ELSE 0 END) AS contacted_seller,
        MAX(CASE WHEN event_name = 'paywall_view' THEN 1 ELSE 0 END) AS viewed_paywall
    FROM events_clean
    GROUP BY user_id
),
funnel AS (
    SELECT
        u.user_id,
        COALESCE(e.viewed_listing, 0) AS viewed_listing,
        COALESCE(e.contacted_seller, 0) AS contacted_seller,
        COALESCE(e.viewed_paywall, 0) AS viewed_paywall,
        COALESCE(p.paid_ever, 0) AS paid
    FROM base_users u
    LEFT JOIN event_flags e ON u.user_id = e.user_id
    LEFT JOIN user_payment_summary p ON u.user_id = p.user_id
)
SELECT
    COUNT(*) AS signups,
    SUM(viewed_listing) AS listing_users,
    SUM(contacted_seller) AS contact_users,
    SUM(viewed_paywall) AS paywall_users,
    SUM(paid) AS paid_users,
    ROUND(100.0 * SUM(viewed_listing) / NULLIF(COUNT(*), 0), 2) AS signup_to_listing_pct,
    ROUND(100.0 * SUM(contacted_seller) / NULLIF(SUM(viewed_listing), 0), 2) AS listing_to_contact_pct,
    ROUND(100.0 * SUM(viewed_paywall) / NULLIF(SUM(contacted_seller), 0), 2) AS contact_to_paywall_pct,
    ROUND(100.0 * SUM(paid) / NULLIF(SUM(viewed_paywall), 0), 2) AS paywall_to_paid_pct
FROM funnel;


-- Q1B. MONTHLY 7-DAY CONVERSION
-- A user converts if their first paid/refunded payment is within 7 days of signup.

SELECT
    u.signup_month,
    COUNT(*) AS eligible_signups,
    SUM(CASE
        WHEN p.first_paid_at_ist >= u.signup_at_ist
         AND p.first_paid_at_ist < u.signup_at_ist + INTERVAL '7 days'
        THEN 1 ELSE 0
    END) AS paid_users_7d,
    ROUND(
        100.0 * SUM(CASE
            WHEN p.first_paid_at_ist >= u.signup_at_ist
             AND p.first_paid_at_ist < u.signup_at_ist + INTERVAL '7 days'
            THEN 1 ELSE 0
        END) / NULLIF(COUNT(*), 0),
        2
    ) AS conversion_7d_pct
FROM base_users u
LEFT JOIN user_payment_summary p ON u.user_id = p.user_id
WHERE u.eligible_7d = 1
GROUP BY u.signup_month
ORDER BY u.signup_month;


-- Q1C. WEEKLY 7-DAY CONVERSION
-- Same calculation as Q1B, grouped by signup week instead of month.

SELECT
    u.signup_week,
    COUNT(*) AS eligible_signups,
    SUM(CASE
        WHEN p.first_paid_at_ist >= u.signup_at_ist
         AND p.first_paid_at_ist < u.signup_at_ist + INTERVAL '7 days'
        THEN 1 ELSE 0
    END) AS paid_users_7d,
    ROUND(
        100.0 * SUM(CASE
            WHEN p.first_paid_at_ist >= u.signup_at_ist
             AND p.first_paid_at_ist < u.signup_at_ist + INTERVAL '7 days'
            THEN 1 ELSE 0
        END) / NULLIF(COUNT(*), 0),
        2
    ) AS conversion_7d_pct
FROM base_users u
LEFT JOIN user_payment_summary p ON u.user_id = p.user_id
WHERE u.eligible_7d = 1
GROUP BY u.signup_week
ORDER BY u.signup_week;


-- Q1D. CHANNEL-WISE MONTHLY CONVERSION AND CHANNEL MIX

SELECT
    u.signup_month,
    u.acquisition_channel,
    COUNT(*) AS eligible_signups,
    ROUND(
        100.0 * COUNT(*) /
        NULLIF(SUM(COUNT(*)) OVER (PARTITION BY u.signup_month), 0),
        2
    ) AS channel_mix_pct,
    SUM(CASE
        WHEN p.first_paid_at_ist >= u.signup_at_ist
         AND p.first_paid_at_ist < u.signup_at_ist + INTERVAL '7 days'
        THEN 1 ELSE 0
    END) AS paid_users_7d,
    ROUND(
        100.0 * SUM(CASE
            WHEN p.first_paid_at_ist >= u.signup_at_ist
             AND p.first_paid_at_ist < u.signup_at_ist + INTERVAL '7 days'
            THEN 1 ELSE 0
        END) / NULLIF(COUNT(*), 0),
        2
    ) AS conversion_7d_pct
FROM base_users u
LEFT JOIN user_payment_summary p ON u.user_id = p.user_id
WHERE u.eligible_7d = 1
GROUP BY u.signup_month, u.acquisition_channel
ORDER BY u.signup_month, u.acquisition_channel;


-- Q1E. OCTOBER VS NOVEMBER CONVERSION BY DEVICE RAM
-- Conditional aggregation puts October and November side by side.

SELECT
    u.device_ram_tier,
    COUNT(*) FILTER (WHERE u.signup_month = '2026-10') AS oct_signups,
    COUNT(*) FILTER (WHERE u.signup_month = '2026-11') AS nov_signups,
    ROUND(
        100.0 * COUNT(*) FILTER (
            WHERE u.signup_month = '2026-10'
              AND p.first_paid_at_ist >= u.signup_at_ist
              AND p.first_paid_at_ist < u.signup_at_ist + INTERVAL '7 days'
        ) / NULLIF(COUNT(*) FILTER (WHERE u.signup_month = '2026-10'), 0),
        2
    ) AS oct_conversion_pct,
    ROUND(
        100.0 * COUNT(*) FILTER (
            WHERE u.signup_month = '2026-11'
              AND p.first_paid_at_ist >= u.signup_at_ist
              AND p.first_paid_at_ist < u.signup_at_ist + INTERVAL '7 days'
        ) / NULLIF(COUNT(*) FILTER (WHERE u.signup_month = '2026-11'), 0),
        2
    ) AS nov_conversion_pct
FROM base_users u
LEFT JOIN user_payment_summary p ON u.user_id = p.user_id
WHERE u.eligible_7d = 1
  AND u.signup_month IN ('2026-10', '2026-11')
GROUP BY u.device_ram_tier
ORDER BY u.device_ram_tier;


-- Q1F. OCTOBER VS NOVEMBER CONVERSION BY STATE
-- Same logic as the device query, grouped by state.

SELECT
    u.state,
    COUNT(*) FILTER (WHERE u.signup_month = '2026-10') AS oct_signups,
    COUNT(*) FILTER (WHERE u.signup_month = '2026-11') AS nov_signups,
    ROUND(
        100.0 * COUNT(*) FILTER (
            WHERE u.signup_month = '2026-10'
              AND p.first_paid_at_ist >= u.signup_at_ist
              AND p.first_paid_at_ist < u.signup_at_ist + INTERVAL '7 days'
        ) / NULLIF(COUNT(*) FILTER (WHERE u.signup_month = '2026-10'), 0),
        2
    ) AS oct_conversion_pct,
    ROUND(
        100.0 * COUNT(*) FILTER (
            WHERE u.signup_month = '2026-11'
              AND p.first_paid_at_ist >= u.signup_at_ist
              AND p.first_paid_at_ist < u.signup_at_ist + INTERVAL '7 days'
        ) / NULLIF(COUNT(*) FILTER (WHERE u.signup_month = '2026-11'), 0),
        2
    ) AS nov_conversion_pct
FROM base_users u
LEFT JOIN user_payment_summary p ON u.user_id = p.user_id
WHERE u.eligible_7d = 1
  AND u.signup_month IN ('2026-10', '2026-11')
GROUP BY u.state
ORDER BY nov_signups DESC
LIMIT 10;


-- ============================================================
-- Q2. MARKETING: CHANNEL ECONOMICS AND META SPEND SPIKE
-- Business question: Which channels are efficient, and did
-- Meta become more expensive during the October spike?
-- ============================================================

-- Q2A. NOVEMBER CHANNEL PERFORMANCE
-- Revenue is calculated per user within 7 days of signup first.
-- This avoids multiplying revenue when a user has multiple payments.

WITH november_spend AS (
    SELECT
        LOWER(TRIM(channel)) AS channel,
        SUM(spend_inr::numeric) AS spend_inr,
        SUM(platform_installs) AS installs
    FROM marketing_spend
    WHERE date::date >= DATE '2026-11-01'
      AND date::date < DATE '2026-12-01'
    GROUP BY LOWER(TRIM(channel))
),
user_7d_revenue AS (
    SELECT
        u.user_id,
        u.acquisition_channel AS channel,
        SUM(CASE
            WHEN bp.status = 'success'
             AND bp.paid_at_ist >= u.signup_at_ist
             AND bp.paid_at_ist < u.signup_at_ist + INTERVAL '7 days'
            THEN bp.amount_inr ELSE 0
        END) AS revenue_7d
    FROM base_users u
    LEFT JOIN base_payments bp ON u.user_id = bp.user_id
    WHERE u.signup_month = '2026-11'
      AND u.eligible_7d = 1
    GROUP BY u.user_id, u.acquisition_channel
),
channel_results AS (
    SELECT
        r.channel,
        COUNT(*) AS signups,
        SUM(CASE
            WHEN p.first_paid_at_ist >= u.signup_at_ist
             AND p.first_paid_at_ist < u.signup_at_ist + INTERVAL '7 days'
            THEN 1 ELSE 0
        END) AS paid_users_7d,
        SUM(r.revenue_7d) AS revenue_7d
    FROM user_7d_revenue r
    JOIN base_users u ON r.user_id = u.user_id
    LEFT JOIN user_payment_summary p ON r.user_id = p.user_id
    GROUP BY r.channel
)
SELECT
    c.channel,
    s.spend_inr,
    s.installs,
    ROUND(s.spend_inr / NULLIF(s.installs, 0), 2) AS cpi_inr,
    c.signups,
    c.paid_users_7d,
    ROUND(100.0 * c.paid_users_7d / NULLIF(c.signups, 0), 2) AS conversion_7d_pct,
    c.revenue_7d,
    ROUND(c.revenue_7d / NULLIF(s.spend_inr, 0), 2) AS revenue_to_spend
FROM channel_results c
LEFT JOIN november_spend s ON c.channel = s.channel
ORDER BY revenue_to_spend DESC NULLS LAST;


-- Q2B. OCTOBER META SPEND SPIKE
-- Compares spend and CPI on 13-15 October with the rest of October.

SELECT
    CASE
        WHEN date::date BETWEEN DATE '2026-10-13' AND DATE '2026-10-15'
        THEN 'Oct 13-15 spike'
        ELSE 'Rest of October'
    END AS period,
    SUM(spend_inr::numeric) AS spend_inr,
    SUM(platform_installs) AS installs,
    ROUND(
        SUM(spend_inr::numeric) / NULLIF(SUM(platform_installs), 0),
        2
    ) AS cpi_inr,
    ROUND(
        100.0 * SUM(spend_inr::numeric) /
        NULLIF(SUM(SUM(spend_inr::numeric)) OVER (), 0),
        2
    ) AS share_of_october_spend_pct
FROM marketing_spend
WHERE LOWER(TRIM(channel)) = 'meta'
  AND date::date >= DATE '2026-10-01'
  AND date::date < DATE '2026-11-01'
GROUP BY period
ORDER BY period;


-- ============================================================
-- Q3. PAYWALL A/B TEST
-- Business question: Which variant has better 7-day conversion
-- and revenue per assigned user? What plans are users buying?
-- ============================================================

-- First calculate payment metrics for each assigned user.
-- Then summarise those user-level metrics by variant.

WITH test_users AS (
    SELECT
        t.user_id,
        UPPER(TRIM(t.variant)) AS variant,
        t.assigned_at::timestamp AS assigned_at_ist
    FROM paywall_test_clean t
    JOIN base_users u ON t.user_id = u.user_id
    WHERE t.assigned_at::timestamp <= TIMESTAMP '2026-12-02 23:59:59'
),
user_test_results AS (
    SELECT
        t.user_id,
        t.variant,
        MAX(CASE
            WHEN p.status IN ('success', 'refunded')
             AND p.paid_at_ist >= t.assigned_at_ist
             AND p.paid_at_ist < t.assigned_at_ist + INTERVAL '7 days'
            THEN 1 ELSE 0
        END) AS paid_7d,
        SUM(CASE
            WHEN p.status = 'success'
             AND p.paid_at_ist >= t.assigned_at_ist
             AND p.paid_at_ist < t.assigned_at_ist + INTERVAL '7 days'
            THEN p.amount_inr ELSE 0
        END) AS revenue_7d,
        SUM(CASE
            WHEN p.status = 'success'
             AND p.plan = '12_month'
             AND p.paid_at_ist >= t.assigned_at_ist
             AND p.paid_at_ist < t.assigned_at_ist + INTERVAL '7 days'
            THEN 1 ELSE 0
        END) AS twelve_month_txns,
        SUM(CASE
            WHEN p.status = 'success'
             AND p.plan = '1_month'
             AND p.paid_at_ist >= t.assigned_at_ist
             AND p.paid_at_ist < t.assigned_at_ist + INTERVAL '7 days'
            THEN 1 ELSE 0
        END) AS one_month_txns
    FROM test_users t
    LEFT JOIN base_payments p ON t.user_id = p.user_id
    GROUP BY t.user_id, t.variant
)
SELECT
    variant,
    COUNT(*) AS assigned_users,
    SUM(paid_7d) AS paid_users_7d,
    ROUND(100.0 * SUM(paid_7d) / NULLIF(COUNT(*), 0), 2) AS conversion_7d_pct,
    SUM(revenue_7d) AS total_revenue_7d,
    ROUND(SUM(revenue_7d) / NULLIF(COUNT(*), 0), 2) AS revenue_per_assigned_user,
    SUM(twelve_month_txns) AS twelve_month_transactions,
    SUM(one_month_txns) AS one_month_transactions
FROM user_test_results
GROUP BY variant
ORDER BY variant;


-- ============================================================
--               THANK YOU
-- ============================================================

