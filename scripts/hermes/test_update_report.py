"""T13. Manual answers for fixed, offline reports."""
import unittest
from dataclasses import replace

from update_report import (CHECKS, Check, Method, Recovery, ScenarioResult, Version, compare_methods,
                           recommend, summarize)


BASE = Version("v1", "1" * 40)
NEW = Version("v2", "2" * 40)
READ = Method("read", "item", "value", "read", "none")
LOOKUP = replace(READ, name="lookup")
RECOVERY = Recovery(BASE, "sample", True, True, 0)
FIXTURE = "fixed-suite"
CASES = (
    ("normal", "public-item", "value", "complete", "allowed", "unchanged"),
    ("failure", "private-item", "refused", "safe", "denied", "unchanged"),
    ("recovery", "restored-item", "value", "complete", "allowed", "one-copy"),
)


def results(rows, **changes):
    args = dict(completed=True, vault_scope=True, fixture=FIXTURE)
    args.update(changes)
    return summarize(rows, NEW, **args)


def baseline_results(version=BASE):
    return summarize((Check(name, version, True, 0, None) for name in CHECKS), version,
                     completed=True, vault_scope=True, fixture=FIXTURE)


def observations(old_names=("read",), new_names=("lookup",), *, base=BASE, candidate=NEW):
    return tuple(tuple(ScenarioResult(version, name, *case, True) for name in names for case in CASES)
                 for version, names in ((base, old_names), (candidate, new_names)))


class T13Report(unittest.TestCase):
    def setUp(self):
        self.rows = [Check(name, NEW, True, 0, None) for name in CHECKS]
        self.inputs = dict(baseline=BASE, expected_base=BASE, candidate=NEW, checks=results(self.rows),
                           boundary=True, fixture="sample", recovery=RECOVERY,
                           previous=(READ,), proposed=(LOOKUP,), comparisons=(),
                           baseline_checks=baseline_results(), scenarios=observations())

    def test_manual_six_method_pairs(self):
        cases = [
            (LOOKUP, "duplicate-candidate"),
            (replace(READ, permission="admin"), "exclude"),
            (replace(READ, effect="write"), "exclude"),
            (replace(READ, inputs="batch"), "exclude"),
            (replace(READ, outputs="count"), "exclude"),
            (replace(READ, permission=None), "hold"),
        ]
        for method, expected in cases:
            with self.subTest(method=method):
                self.assertEqual(compare_methods(READ, method), expected)
                report = recommend(**dict(self.inputs, proposed=(method,)))
                self.assertEqual(report.duplicates, (("read", "lookup"),)
                                 if expected == "duplicate-candidate" else ())
                if expected == "exclude":
                    self.assertEqual(report.decision, "hold")
                    self.assertIn("method-mismatch", report.reasons)
                elif expected == "hold":
                    self.assertEqual(report.decision, "hold")
                    self.assertIn("method-evidence", report.reasons)

    def test_unchanged_method_is_not_a_new_candidate(self):
        self.assertEqual(compare_methods(READ, READ), "unchanged")
        for proposed, duplicates in (((READ,), ()), ((READ, LOOKUP), (("read", "lookup"),))):
            with self.subTest(proposed=proposed):
                scenarios = observations(new_names=tuple(method.name for method in proposed))
                report = recommend(**dict(self.inputs, proposed=proposed, scenarios=scenarios))
                self.assertEqual(report.decision, "review")
                self.assertEqual(report.reasons, ())
                self.assertEqual(report.duplicates, duplicates)
        aliases = recommend(**dict(self.inputs, previous=(READ, LOOKUP), proposed=(LOOKUP, READ),
                                  scenarios=observations(("read", "lookup"), ("lookup", "read"))))
        self.assertEqual(aliases.decision, "review")
        self.assertEqual(aliases.duplicates, ())

    def test_mixed_list_retains_valid_pair_but_holds_report(self):
        write = Method("write", "item", "value", "admin", "change")
        for permission, reason in (("read", "method-mismatch"), (None, "method-evidence")):
            changed = replace(write, permission=permission)
            with self.subTest(permission=permission):
                report = recommend(**dict(self.inputs, previous=(READ, write), proposed=(LOOKUP, changed)))
                self.assertEqual(report.duplicates, (("read", "lookup"),))
                self.assertEqual(report.decision, "hold")
                self.assertIn(reason, report.reasons)

    def test_different_names_require_explicit_correspondence_for_mismatch(self):
        other = replace(READ, name="read_more", permission="admin")
        inputs = dict(self.inputs, proposed=(LOOKUP, other))
        unrelated = recommend(**inputs)
        self.assertEqual(unrelated.decision, "review")
        self.assertEqual(unrelated.duplicates, (("read", "lookup"),))
        paired = recommend(**dict(inputs, comparisons=(("read", "read_more"),)))
        self.assertEqual(paired.decision, "hold")
        self.assertIn("method-mismatch", paired.reasons)
        self.assertEqual(paired.duplicates, unrelated.duplicates)
        missing = recommend(**dict(inputs, comparisons=(("read", "absent"),)))
        self.assertEqual(missing.decision, "hold")
        self.assertIn("method-evidence", missing.reasons)

    def test_malformed_comparisons_hold_without_losing_valid_evidence(self):
        pair = ("read", "lookup")
        for table in (None, 1, "", {}, [pair], (None,), ("ab",), (list(pair),),
                      ((),), (("read",),), (pair + ("extra",),), (([], "lookup"),),
                      ((None, "lookup"),), (("read", " "),), (("absent", "lookup"),)):
            with self.subTest(table=table):
                report = recommend(**dict(self.inputs, comparisons=table))
                self.assertEqual(report.decision, "hold")
                self.assertIn("method-evidence", report.reasons)
                self.assertEqual(report.duplicates, (pair,))

    def test_bad_row_does_not_suppress_other_blockers(self):
        other = replace(READ, name="fetch", effect="write")
        changes = dict(proposed=(LOOKUP, other), checks=results(self.rows[1:]),
                       comparisons=(("read",), ("read", "fetch")))
        report = recommend(**dict(self.inputs, **changes))
        self.assertEqual(report.decision, "hold")
        self.assertCountEqual(report.reasons, (CHECKS[0], "method-evidence", "method-mismatch", "scenario-evidence"))
        self.assertEqual(report.duplicates, (("read", "lookup"),))

    def test_two_characters_are_not_a_pair_of_names(self):
        changes = dict(previous=(replace(READ, name="a"),), proposed=(replace(LOOKUP, name="b"),),
                       comparisons=("ab",))
        report = recommend(**dict(self.inputs, **changes))
        self.assertEqual(report.decision, "hold")
        self.assertIn("method-evidence", report.reasons)

    def test_unknown_semantics_are_not_evidence(self):
        for field in ("inputs", "outputs", "permission", "effect"):
            for value in ("unknown", " UnKnOwN "):
                old = replace(READ, **{field: value})
                new = replace(LOOKUP, **{field: value})
                for left, right in ((old, LOOKUP), (READ, new), (old, new)):
                    with self.subTest(field=field, left=left, right=right):
                        report = recommend(**dict(self.inputs, previous=(left,), proposed=(right,)))
                        self.assertEqual(report.decision, "hold")
                        self.assertIn("method-evidence", report.reasons)
                        self.assertEqual(report.duplicates, ())
                        self.assertEqual(compare_methods(left, right), "hold")

    def test_valid_pair_table_does_not_imply_unlisted_matches(self):
        write = replace(READ, name="write", effect="change")
        other = replace(READ, name="read_more", permission="admin")
        changes = dict(previous=(READ, write), proposed=(LOOKUP, replace(write, name="store"), other),
                       scenarios=observations(("read", "write"), ("lookup", "store")))
        pairs = (("read", "lookup"), ("write", "store"))
        for table in ((), pairs, pairs[::-1], pairs[:1]):
            with self.subTest(table=table):
                changes["comparisons"] = table
                report = recommend(**dict(self.inputs, **changes))
                self.assertEqual(report.decision, "review")
                self.assertEqual(report.duplicates, pairs)

    def test_omitted_correspondence_is_unconfirmed_even_with_complete_compatibility(self):
        renamed = replace(READ, name="read_more", permission="admin")
        inputs = dict(self.inputs, proposed=(LOOKUP, renamed))
        del inputs["comparisons"]
        report = recommend(**inputs)
        self.assertEqual(report.decision, "hold")
        self.assertIn("method-evidence", report.reasons)
        self.assertEqual(report.duplicates, (("read", "lookup"),))

    def test_unmatched_original_method_is_held(self):
        write = Method("write", "item", "value", "admin", "change")
        for previous, proposed in (
            ((READ,), (replace(LOOKUP, name="read_more", permission="admin"),)),
            ((READ, write), (LOOKUP,)),
        ):
            with self.subTest(proposed=proposed):
                report = recommend(**dict(self.inputs, previous=previous, proposed=proposed))
                self.assertEqual(report.decision, "hold")
                self.assertIn("method-missing", report.reasons)

    def test_candidate_requires_a_provably_newer_release(self):
        for base_tag, new_tag, expected in (
            ("v1.10.0", "v1.9.9", "hold"),
            ("v2", "v1", "hold"),
            ("v2", "2.0.0", "hold"),
            ("v2", "unknown", "hold"),
            ("v2", "v3.0.0-rc.1", "hold"),
            ("v1.9.9", "v1.10.0", "review"),
        ):
            with self.subTest(base=base_tag, candidate=new_tag):
                base, new = replace(BASE, tag=base_tag), replace(NEW, tag=new_tag)
                rows = [replace(row, candidate=new) for row in self.rows]
                changes = dict(baseline=base, expected_base=base, candidate=new,
                               checks=summarize(rows, new, completed=True, vault_scope=True, fixture=FIXTURE),
                               recovery=replace(RECOVERY, version=base), baseline_checks=baseline_results(base),
                               scenarios=observations(base=base, candidate=new))
                self.assertEqual(recommend(**dict(self.inputs, **changes)).decision, expected)

    def test_unknown_method_name_is_neither_coverage_nor_duplicate_evidence(self):
        for version in ("unknown", " UnKnOwN "):
            with self.subTest(name=version):
                unknown = replace(LOOKUP, name=version)
                for previous, proposed in (((READ,), (unknown,)), ((unknown,), (LOOKUP,))):
                    report = recommend(**dict(self.inputs, previous=previous, proposed=proposed))
                    self.assertEqual(report.decision, "hold")
                    self.assertIn("method-evidence", report.reasons)
                    self.assertEqual(report.duplicates, ())

    def test_ambiguous_alias_and_duplicate_correspondence_are_held(self):
        second = replace(LOOKUP, name="search")
        alias = replace(READ, name="get")
        cases = (
            dict(proposed=(LOOKUP, second)),
            dict(previous=(READ, alias)),
            dict(comparisons=(("read", "lookup"), ("read", "lookup"))),
            dict(proposed=(LOOKUP, second), comparisons=(("read", "lookup"), ("read", "search"))),
            dict(previous=(READ, alias), comparisons=(("read", "lookup"), ("get", "lookup"))),
        )
        for changes in cases:
            with self.subTest(changes=changes):
                report = recommend(**dict(self.inputs, **changes))
                self.assertEqual(report.decision, "hold")
                self.assertIn("method-evidence", report.reasons)
        explicit = recommend(**dict(self.inputs, proposed=(LOOKUP, second), comparisons=(("read", "lookup"),),
                                    scenarios=observations(new_names=("lookup", "search"))))
        self.assertEqual(explicit.decision, "review")

    def test_manual_sixteen_decisions(self):
        def changed(**values):
            return results([replace(self.rows[0], **values)] + self.rows[1:])

        cases = {
            "complete": ("review", {}),
            "no-new": ("unnecessary", dict(candidate=BASE, checks=None, recovery=None)),
            "unknown": ("hold", dict(candidate=None)),
            "base-mismatch": ("hold", dict(baseline=Version("v1", "4"*40))),
            "unverified-commit": ("hold", dict(candidate=Version("v2", None))),
            "compat-failed": ("hold", dict(checks=changed(exit_code=1))),
            "compat-not-run": ("hold", dict(checks=changed(ran=False))),
            "compat-omitted": ("hold", dict(checks=results(self.rows[1:]))),
            "compat-interrupted": ("hold", dict(checks=changed(interrupted="stop"))),
            "mixed-candidate": ("hold", dict(checks=changed(candidate=BASE))),
            "rollback-read": ("hold", dict(recovery=replace(RECOVERY, readable=False))),
            "rollback-start": ("hold", dict(recovery=replace(RECOVERY, started=False))),
            "rollback-duplicate": ("hold", dict(recovery=replace(RECOVERY, duplicates=1))),
            "rollback-unknown": ("hold", dict(recovery=None)),
            "boundary-violation": ("hold", dict(boundary=False)),
            "unclear": ("hold", dict(proposed=(replace(LOOKUP, effect=None),))),
        }
        for label, (expected, changes) in cases.items():
            with self.subTest(label=label):
                report = recommend(**dict(self.inputs, **changes))
                self.assertEqual(report.decision, expected)
                if expected == "hold":
                    self.assertTrue(report.reasons)

    def test_mismatched_or_absent_evidence(self):
        for change in (dict(candidate=Version("v3", "5"*40)), dict(checks=None),
                       dict(baseline=None), dict(candidate=Version("v1", NEW.commit)),
                       dict(candidate=Version("v2", BASE.commit)),
                       dict(checks=results(self.rows, vault_scope=False)),
                       dict(recovery=replace(RECOVERY, version=NEW)), dict(fixture="other"),
                       dict(recovery=replace(RECOVERY, duplicates=False)),
                       dict(previous=()), dict(proposed=()), dict(proposed=(LOOKUP, LOOKUP))):
            with self.subTest(change=change):
                self.assertEqual(recommend(**dict(self.inputs, **change)).decision, "hold")

    def test_all_pairs_are_checked(self):
        write = Method("write", "item", "value", "admin", "change")
        changes = dict(previous=(READ, write), proposed=(replace(write, name="store"), LOOKUP),
                       scenarios=observations(("read", "write"), ("store", "lookup")))
        report = recommend(**dict(self.inputs, **changes))
        self.assertEqual(report.duplicates, (("read", "lookup"), ("write", "store")))
        self.assertEqual(report.decision, "review")

    def test_same_normal_failure_and_recovery_fixtures_are_compared(self):
        cases, after = self.inputs["scenarios"]
        new = Method("export", "item", "file", "read", "none")
        inputs = dict(self.inputs, proposed=(LOOKUP, new))
        result = recommend(**inputs)
        self.assertEqual(result.decision, "review")
        self.assertEqual(result.new_features, ("export",))
        self.assertEqual([row.outcome for row in result.scenarios], ["equivalent"] * 3)
        for index, values, expected, differences in (
            (0, dict(quality="partial"), "different", ("quality",)),
            (1, dict(permission="allowed"), "different", ("permission",)),
            (2, dict(data="two-copies"), "different", ("data",)),
            (1, dict(fixture="other"), "different-fixture", ()),
            (1, dict(version=BASE), "unverified-version", ()),
            (0, dict(quality=None), "unobserved", ()),
            (2, dict(met_expectation=False), "unexpected-outcome", ()),
        ):
            with self.subTest(values=values):
                changed = after[:index] + (replace(after[index], **values),) + after[index+1:]
                rejected = recommend(**dict(inputs, scenarios=(cases, changed)))
                self.assertEqual(rejected.decision, "hold")
                self.assertIn("scenario-evidence", rejected.reasons)
                self.assertEqual(rejected.scenarios[index].outcome, expected)
                self.assertEqual(rejected.scenarios[index].differences, differences)
        for observed, expected in ((after[:2], "missing"), (after + after[2:], "duplicate")):
            with self.subTest(expected=expected):
                report = recommend(**dict(inputs, scenarios=(cases, observed)))
                self.assertEqual(report.decision, "hold")
                self.assertEqual(report.scenarios[2].outcome, expected)

    def test_review_requires_both_check_ledgers_and_all_scenario_evidence(self):
        baseline = self.inputs["baseline_checks"]
        candidate = self.inputs["checks"]
        incomplete = {key: value for key, value in self.inputs.items() if key not in ("baseline_checks", "scenarios")}
        report = recommend(**incomplete)
        self.assertEqual(report.decision, "hold")
        self.assertEqual(report.reasons, ("baseline-checks", "scenario-evidence"))
        for changes, reasons in (
            (dict(baseline_checks=None, scenarios=None), ("baseline-checks", "scenario-evidence")),
            (dict(baseline_checks=None), ("baseline-checks",)),
            (dict(baseline_checks=replace(baseline, rows=baseline.rows[1:])), ("baseline-checks",)),
            (dict(baseline_checks=replace(baseline, fixture="other")), ("baseline-checks",)),
            (dict(checks=replace(candidate, fixture=None)), ("baseline-checks",)),
            (dict(scenarios=None), ("scenario-evidence",)),
            (dict(scenarios=((), ())), ("scenario-evidence",)),
            (dict(baseline_checks=replace(baseline, fixture="other"), scenarios=None),
             ("baseline-checks", "scenario-evidence")),
        ):
            with self.subTest(changes=changes):
                report = recommend(**dict(self.inputs, **changes))
                self.assertEqual(report.decision, "hold")
                self.assertEqual(report.reasons, reasons)


if __name__ == "__main__":
    unittest.main()
