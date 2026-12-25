"""Unit tests for skills/focuscut/scripts/verify_plan.py."""
from __future__ import annotations

import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPT_PATH = Path(__file__).resolve().parents[1] / "scripts" / "verify_plan.py"
sys.path.insert(0, str(SCRIPT_PATH.parent))
import verify_plan  # noqa: E402


class VerifyPlanTests(unittest.TestCase):
    def _base_context(self) -> dict:
        return {
            "projectFingerprint": "proj_abc",
            "contextFingerprint": "ctx_123",
            "fillerCandidates": [
                {
                    "id": "filler_0001",
                    "wordIndex": 1,
                    "text": "嗯",
                    "startUs": 1_000_000,
                    "endUs": 1_200_000,
                    "category": "certain",
                    "overlapsActivity": False,
                },
                {
                    "id": "filler_0002",
                    "wordIndex": 5,
                    "text": "um",
                    "startUs": 4_000_000,
                    "endUs": 4_250_000,
                    "category": "certain",
                    "overlapsActivity": True,
                },
                {
                    "id": "filler_0003",
                    "wordIndex": 8,
                    "text": "然后",
                    "startUs": 6_000_000,
                    "endUs": 6_250_000,
                    "category": "contextual",
                    "overlapsActivity": False,
                },
            ],
        }

    def test_fingerprint_mismatch_returns_exit_2(self) -> None:
        ctx = self._base_context()
        plan = {
            "projectFingerprint": "proj_stale",
            "contextFingerprint": "ctx_123",
            "cuts": [],
        }
        code, report = verify_plan.verify(ctx, plan)
        self.assertEqual(code, 2)
        self.assertFalse(report["ok"])
        self.assertEqual(report["error"], "fingerprint_mismatch")

    def test_uncovered_certain_filler_returns_exit_1(self) -> None:
        ctx = self._base_context()
        plan = {
            "projectFingerprint": "proj_abc",
            "contextFingerprint": "ctx_123",
            "cuts": [{"fromWordIndex": 1, "toWordIndex": 1}],
        }
        code, report = verify_plan.verify(ctx, plan)
        self.assertEqual(code, 1)
        self.assertEqual(report["coveredByCut"], ["filler_0001"])
        self.assertEqual(len(report["unresolved"]), 1)
        self.assertEqual(report["unresolved"][0]["id"], "filler_0002")

    def test_cut_plus_audit_covers_all_and_flags_activity_overlap(self) -> None:
        ctx = self._base_context()
        plan = {
            "projectFingerprint": "proj_abc",
            "contextFingerprint": "ctx_123",
            "cuts": [{"sourceStartUs": 900_000, "sourceEndUs": 1_300_000}],
        }
        audit = {
            "fillers": [
                {"id": "filler_0002", "decision": "review", "reason": "与点击保存按钮重叠"}
            ]
        }
        code, report = verify_plan.verify(ctx, plan, audit)
        self.assertEqual(code, 0)
        self.assertTrue(report["ok"])
        self.assertEqual(report["coveredByCut"], ["filler_0001"])
        self.assertEqual(report["accountedByAudit"], ["filler_0002"])
        self.assertEqual(report["unresolved"], [])

    def test_cutting_overlapping_filler_emits_warning(self) -> None:
        ctx = self._base_context()
        plan = {
            "projectFingerprint": "proj_abc",
            "contextFingerprint": "ctx_123",
            "cuts": [{"fromWordIndex": 1, "toWordIndex": 5}],
        }
        code, report = verify_plan.verify(ctx, plan)
        self.assertEqual(code, 0)
        self.assertEqual(report["activityOverlapWarnings"], ["filler_0002"])

    def test_cli_invocation_end_to_end(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            ctx_path = Path(tmp) / "ctx.json"
            plan_path = Path(tmp) / "plan.json"
            ctx_path.write_text(json.dumps(self._base_context()), encoding="utf-8")
            plan_path.write_text(
                json.dumps(
                    {
                        "projectFingerprint": "proj_abc",
                        "contextFingerprint": "ctx_123",
                        "cuts": [
                            {"fromWordIndex": 1, "toWordIndex": 1},
                            {"fromWordIndex": 5, "toWordIndex": 5},
                        ],
                    }
                ),
                encoding="utf-8",
            )
            proc = subprocess.run(
                [sys.executable, "-B", str(SCRIPT_PATH), "--context", str(ctx_path), "--plan", str(plan_path)],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(proc.returncode, 0, proc.stderr)
            payload = json.loads(proc.stdout)
            self.assertTrue(payload["ok"])


if __name__ == "__main__":
    unittest.main()
