// @ts-check
const { defineConfig, devices } = require("@playwright/test")

const HOST = "127.0.0.1"
const PORT = process.env.E2E_PORT || "3009"
const BASE_URL = `http://${HOST}:${PORT}`

// End-to-end browser tests. The webServer boots a real Rails server (Puma
// directly, bypassing Thruster) in development — whose seeds create the
// demo@remedium.test login — with Tailwind built so there are no asset 404s.
module.exports = defineConfig({
  testDir: "./e2e",
  fullyParallel: false,
  workers: 1,
  forbidOnly: !!process.env.CI,
  retries: process.env.CI ? 1 : 0,
  reporter: process.env.CI ? "list" : "line",
  use: {
    baseURL: BASE_URL,
    trace: "on-first-retry"
  },
  projects: [
    { name: "chromium", use: { ...devices["Desktop Chrome"] } }
  ],
  webServer: {
    command: `bin/rails db:prepare && bin/rails tailwindcss:build && bundle exec puma -b tcp://${HOST}:${PORT} -e development`,
    url: `${BASE_URL}/up`,
    reuseExistingServer: !process.env.CI,
    timeout: 180 * 1000,
    env: { RAILS_ENV: "development" }
  }
})
