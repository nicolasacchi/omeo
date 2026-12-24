# Run with bin/ci; .githooks/pre-push runs it before every push.
# Keep it in line with .github/workflows/ci.yml.

CI.run do
  step "Setup: Gems", "bundle check"

  step "Style: Ruby", "bin/rubocop"

  step "Security: Gem audit", "bin/bundler-audit"
  step "Security: Importmap vulnerability audit", "bin/importmap audit"
  step "Security: Brakeman code analysis", "bin/brakeman --quiet --no-pager --exit-on-warn --exit-on-error"

  step "Tests: Rails", "bin/rails test"
  step "Tests: Seeds", "env RAILS_ENV=test bin/rails db:seed:replant"
  step "Tests: CLI", "cd cli && test -z \"$(gofmt -l .)\" && go vet ./... && go test ./... && ../bin/build-cli --release ../tmp/cli"
  # A database and port of its own: the result must not depend on the demo data
  # or on a server left running.
  step "Tests: Browser", "rm -f storage/e2e.sqlite3* && env CI=1 E2E_PORT=3019 DATABASE_URL=sqlite3:storage/e2e.sqlite3 npx playwright test"
end
