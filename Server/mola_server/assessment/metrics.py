"""Read scoped assessment delivery and provider usage from the operator's database."""
from argparse import ArgumentParser, ArgumentTypeError
from datetime import UTC, date, datetime, time
from decimal import Decimal, InvalidOperation
import json
import re
from uuid import UUID

from psycopg import Error as DatabaseError

from ..config import Settings
from ..database import connect
from ..usage import ledger_environment


def summary(db, environment, start, end, *, provider=None, model=None, input_rate=None, output_rate=None, cached_rate=None):
    """Group jobs by route for a UTC admission window and count provider use separately."""
    values = {
        "environment": environment, "start": start, "end": end, "provider": provider, "model": model,
        "input_rate": input_rate, "output_rate": output_rate, "cached_rate": cached_rate,
    }
    return db.execute(
        """
        WITH cohort AS (
            SELECT j.recipient_id AS provider, j.provider_model AS model, j.task_kind,
                j.execution_state, j.metering_state, j.units, j.resolution_deadline,
                a.job_id IS NOT NULL AS has_attempt, a.started_at, a.elapsed_ms,
                a.input_tokens, a.output_tokens, a.cached_input_tokens,
                GREATEST(0, (EXTRACT(EPOCH FROM (a.started_at - j.created_at)) * 1000)::bigint) AS queue_wait_ms,
                CASE WHEN %(cached_rate)s::numeric IS NULL THEN
                    (a.input_tokens * %(input_rate)s::numeric + a.output_tokens * %(output_rate)s::numeric) / 1000000
                ELSE
                    ((a.input_tokens - a.cached_input_tokens) * %(input_rate)s::numeric
                     + a.cached_input_tokens * %(cached_rate)s::numeric
                     + a.output_tokens * %(output_rate)s::numeric) / 1000000
                END AS estimated_cost
            FROM assessment_jobs j LEFT JOIN assessment_provider_attempts a ON a.job_id = j.id
            WHERE j.environment = %(environment)s AND j.created_at >= %(start)s AND j.created_at < %(end)s
              AND (%(provider)s::text IS NULL OR j.recipient_id = %(provider)s)
              AND (%(model)s::text IS NULL OR j.provider_model = %(model)s)
        )
        SELECT provider, model, task_kind, count(*) AS jobs,
            count(*) FILTER (WHERE execution_state = 'succeeded') AS delivered,
            (count(*) FILTER (WHERE execution_state = 'succeeded'))::numeric
                / NULLIF(count(*) FILTER (WHERE execution_state IN ('succeeded', 'failed', 'cancelled', 'expired')), 0)
                AS valid_report_rate,
            count(*) FILTER (WHERE execution_state = 'failed') AS failed,
            count(*) FILTER (WHERE execution_state = 'cancelled') AS cancelled,
            count(*) FILTER (WHERE execution_state = 'expired') AS expired,
            count(*) FILTER (WHERE execution_state = 'outcomeUnknown') AS awaiting_review,
            count(*) FILTER (WHERE resolution_deadline <= now() AND metering_state = 'held') AS overdue_reviews,
            COALESCE(sum(units) FILTER (WHERE metering_state IN ('reserved', 'held')), 0) AS reserved_units,
            count(*) FILTER (WHERE started_at IS NOT NULL OR elapsed_ms IS NOT NULL) AS started_attempts,
            count(*) FILTER (WHERE (started_at IS NOT NULL OR elapsed_ms IS NOT NULL)
                AND (input_tokens IS NULL OR output_tokens IS NULL)) AS started_attempts_without_usage,
            count(*) FILTER (WHERE has_attempt AND started_at IS NULL AND elapsed_ms IS NULL) AS attempts_without_start_evidence,
            count(*) FILTER (WHERE input_tokens IS NOT NULL AND output_tokens IS NOT NULL) AS metered_attempts,
            count(*) FILTER (WHERE input_tokens IS NOT NULL AND output_tokens IS NOT NULL AND execution_state <> 'succeeded')
                AS metered_undelivered_attempts,
            sum(input_tokens) AS observed_input_tokens, sum(output_tokens) AS observed_output_tokens,
            sum(cached_input_tokens) AS observed_cached_tokens,
            percentile_disc(0.95) WITHIN GROUP (ORDER BY queue_wait_ms)
                FILTER (WHERE started_at IS NOT NULL) AS queue_wait_p95_ms,
            count(estimated_cost) AS priced_attempts, sum(estimated_cost) AS estimated_provider_cost,
            percentile_disc(0.95) WITHIN GROUP (ORDER BY estimated_cost) AS priced_attempt_p95,
            sum(estimated_cost) / NULLIF(count(*) FILTER (WHERE execution_state = 'succeeded'), 0)
                AS estimated_provider_cost_per_delivered_report
        FROM cohort GROUP BY provider, model, task_kind ORDER BY provider, model, task_kind
        """,
        values,
    ).fetchall()


def job_status(db, environment, job_id):
    return db.execute(
        """
        SELECT j.id AS job_id, j.task_kind, j.execution_state, j.metering_state, j.units,
            j.created_at, j.next_review_at, j.resolution_deadline, j.error_code AS delivery_error,
            j.recipient_id AS provider, j.provider_model AS model,
            a.started_at, a.observed_at, a.provider_outcome, a.provider_error_code, a.provider_request_id,
            a.input_tokens, a.output_tokens, a.cached_input_tokens, a.elapsed_ms
        FROM assessment_jobs j LEFT JOIN assessment_provider_attempts a ON a.job_id = j.id
        WHERE j.environment = %s AND j.id = %s
        """,
        (environment, job_id),
    ).fetchone()


def _price(value):
    try:
        amount = Decimal(value)
    except InvalidOperation as error:
        raise ArgumentTypeError("expected a nonnegative price per million tokens") from error
    if not amount.is_finite() or amount < 0:
        raise ArgumentTypeError("expected a finite nonnegative price per million tokens")
    return amount


def main():
    parser = ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    window = commands.add_parser("summary", help="summarize one UTC date window")
    window.add_argument("--start", type=date.fromisoformat, required=True, help="first UTC date, inclusive")
    window.add_argument("--end", type=date.fromisoformat, required=True, help="last UTC date, exclusive")
    window.add_argument("--provider")
    window.add_argument("--model")
    window.add_argument("--currency")
    window.add_argument("--input-rate", type=_price)
    window.add_argument("--output-rate", type=_price)
    window.add_argument("--cached-input-rate", type=_price)
    job = commands.add_parser("job", help="inspect one job by its service receipt ID")
    job.add_argument("job_id", type=UUID)
    args = parser.parse_args()

    if args.command == "summary":
        if args.end <= args.start:
            parser.error("--end must be after --start")
        has_prices = any(value is not None for value in (args.input_rate, args.output_rate, args.cached_input_rate, args.currency))
        if has_prices and (not args.provider or not args.model or not re.fullmatch(r"[A-Z]{3}", args.currency or "")
                           or args.input_rate is None or args.output_rate is None):
            parser.error("prices require --provider, --model, --currency, --input-rate and --output-rate")

    try:
        settings = Settings.from_env()
        environment = ledger_environment(settings.environment)
        with connect(settings) as db, db.transaction():
            db.execute("SET TRANSACTION READ ONLY")
            if args.command == "job":
                result = {"environment": environment, "job": job_status(db, environment, args.job_id)}
            else:
                start = datetime.combine(args.start, time.min, tzinfo=UTC)
                end = datetime.combine(args.end, time.min, tzinfo=UTC)
                result = {
                    "environment": environment, "start_utc": start, "end_utc": end, "currency": args.currency,
                    "input_rate": args.input_rate, "output_rate": args.output_rate, "cached_input_rate": args.cached_input_rate,
                    "routes": summary(db, environment, start, end, provider=args.provider, model=args.model,
                                      input_rate=args.input_rate, output_rate=args.output_rate, cached_rate=args.cached_input_rate),
                }
    except ValueError as error:
        parser.error(str(error))
    except DatabaseError as error:
        parser.exit(1, f"Unable to read assessment metrics ({type(error).__name__}).\n")
    print(json.dumps(result, default=str, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
