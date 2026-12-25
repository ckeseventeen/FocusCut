#!/usr/bin/env python3
"""Verify dual fingerprints and certain filler-word coverage for FocusCut Agent proposals.

Exit codes:
  0: Dual fingerprints match and every certain/stutter filler is accounted for.
  1: One or more certain/stutter filler candidates remain uncovered without an audit decision.
  2: Invalid input file, malformed JSON, or fingerprint mismatch.
"""
from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path
from typing import Any


def load_json(path: str) -> dict[str, Any]:
    with Path(path).open("r", encoding="utf-8") as fh:
        data = json.load(fh)
    if not isinstance(data, dict):
        raise ValueError(f"{path}: expected top-level JSON object")
    return data


def covered_by_cuts(
    candidate: dict[str, Any],
    cuts: list[dict[str, Any]],
) -> bool:
    word_index = candidate.get("wordIndex")
    start_us = candidate.get("startUs")
    end_us = candidate.get("endUs")
    for cut in cuts:
        if not isinstance(cut, dict):
            continue
        from_idx = cut.get("fromWordIndex")
        to_idx = cut.get("toWordIndex")
        if (
            isinstance(word_index, int)
            and isinstance(from_idx, int)
            and isinstance(to_idx, int)
            and from_idx <= word_index <= to_idx
        ):
            return True
        c_start = cut.get("sourceStartUs")
        c_end = cut.get("sourceEndUs")
        if (
            isinstance(start_us, int)
            and isinstance(end_us, int)
            and isinstance(c_start, int)
            and isinstance(c_end, int)
            and c_start <= start_us
            and c_end >= end_us
        ):
            return True
    return False


def verify(
    context: dict[str, Any],
    plan: dict[str, Any],
    audit: dict[str, Any] | None = None,
) -> tuple[int, dict[str, Any]]:
    ctx_proj_fp = context.get("projectFingerprint")
    ctx_ctx_fp = context.get("contextFingerprint")
    plan_proj_fp = plan.get("projectFingerprint")
    plan_ctx_fp = plan.get("contextFingerprint")

    if not all(isinstance(v, str) and v for v in [ctx_proj_fp, ctx_ctx_fp, plan_proj_fp, plan_ctx_fp]):
        return 2, {"ok": False, "error": "missing_fingerprints"}

    if ctx_proj_fp != plan_proj_fp or ctx_ctx_fp != plan_ctx_fp:
        return 2, {
            "ok": False,
            "error": "fingerprint_mismatch",
            "expectedProjectFingerprint": ctx_proj_fp,
            "actualProjectFingerprint": plan_proj_fp,
            "expectedContextFingerprint": ctx_ctx_fp,
            "actualContextFingerprint": plan_ctx_fp,
        }

    cuts = plan.get("cuts", [])
    if not isinstance(cuts, list):
        return 2, {"ok": False, "error": "plan.cuts must be a list"}

    audit_decisions: dict[str, dict[str, Any]] = {}
    if audit is not None:
        raw_items = audit.get("fillers", [])
        if not isinstance(raw_items, list):
            return 2, {"ok": False, "error": "audit.fillers must be a list"}
        for item in raw_items:
            if not isinstance(item, dict):
                continue
            fid = item.get("id")
            decision = item.get("decision")
            reason = item.get("reason")
            if (
                isinstance(fid, str)
                and decision in {"cut", "keep", "review"}
                and isinstance(reason, str)
                and reason.strip()
            ):
                audit_decisions[fid] = item

    fillers = context.get("fillerCandidates", [])
    if not isinstance(fillers, list):
        return 2, {"ok": False, "error": "context.fillerCandidates must be a list"}

    covered_ids: list[str] = []
    audited_ids: list[str] = []
    unresolved: list[dict[str, Any]] = []
    activity_warnings: list[str] = []

    for candidate in fillers:
        if not isinstance(candidate, dict):
            continue
        category = candidate.get("category")
        if category not in {"certain", "stutter_repeat"}:
            continue
        fid = str(candidate.get("id", ""))
        is_cut = covered_by_cuts(candidate, cuts)
        if is_cut:
            covered_ids.append(fid)
            if candidate.get("overlapsActivity"):
                activity_warnings.append(fid)
        elif fid in audit_decisions:
            audited_ids.append(fid)
        else:
            unresolved.append(
                {
                    "id": fid,
                    "wordIndex": candidate.get("wordIndex"),
                    "text": candidate.get("text"),
                    "category": category,
                    "overlapsActivity": bool(candidate.get("overlapsActivity")),
                }
            )

    ok = len(unresolved) == 0
    return (0 if ok else 1), {
        "ok": ok,
        "fingerprintMatched": True,
        "coveredByCut": covered_ids,
        "accountedByAudit": audited_ids,
        "unresolved": unresolved,
        "activityOverlapWarnings": activity_warnings,
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Verify FocusCut Agent proposal fingerprints and filler coverage.")
    parser.add_argument("--context", required=True, help="Path to context.json from focuscut-cli context")
    parser.add_argument("--plan", required=True, help="Path to proposal JSON")
    parser.add_argument("--audit", help="Optional path to filler audit JSON")
    args = parser.parse_args(argv)

    try:
        context = load_json(args.context)
        plan = load_json(args.plan)
        audit = load_json(args.audit) if args.audit else None
    except (OSError, ValueError, json.JSONDecodeError) as exc:
        print(json.dumps({"ok": False, "error": str(exc)}, ensure_ascii=False, indent=2))
        return 2

    code, report = verify(context, plan, audit)
    print(json.dumps(report, ensure_ascii=False, indent=2))
    return code


if __name__ == "__main__":
    sys.exit(main())
