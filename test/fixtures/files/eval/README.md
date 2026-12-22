# eval:vision fixture photos

`rake eval:vision` (see `lib/tasks/eval.rake` and `doc/eval-harness.md`) scores
the real vision adapter against a hand-labeled golden set. This directory is
intentionally empty in git — no user tube photos are committed to the repo.

To add a case locally:

1. Drop an anonymized tube photo here, e.g. `tray_01.jpg` (crop out anything
   identifying; the harness only needs the tubes themselves).
2. Add a matching entry to `test/fixtures/files/eval/vision_golden.yml`:

   ```yaml
   tray_01.jpg:
     - name: Belladonna
       potency: "30"
       scale: CH
     - name: Arnica Montana
       potency: "9"
       scale: CH
   ```

3. Run `bin/rails eval:vision` with `OPENROUTER_API_KEY` or `LUMO_API_KEY` set.

With no photos here and an empty golden file, `rake eval:vision` prints a
no-op message and exits 0 — it never fails a keyless/fixture-less environment
(e.g. CI).
