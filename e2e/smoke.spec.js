// @ts-check
const { test, expect } = require("@playwright/test")

const DEMO = { email: "demo@remedium.test", password: "password123" }

// Collects CSP-violation console errors; the app must produce none (Turbo's
// progress-bar inline <style> must pick up the per-request nonce).
function trackCspErrors(page) {
  const csp = []
  page.on("console", (msg) => {
    if (msg.type() === "error" && /Content Security Policy/i.test(msg.text())) {
      csp.push(msg.text())
    }
  })
  return csp
}

async function signIn(page) {
  await page.goto("/users/sign_in")
  await page.fill('input[name="user[email]"]', DEMO.email)
  await page.fill('input[name="user[password]"]', DEMO.password)
  await page.locator('input[name="user[password]"]').press("Enter")
  await expect(page.getByRole("heading", { name: "Dashboard" })).toBeVisible()
}

test("guest home page renders and links to sign in", async ({ page }) => {
  const csp = trackCspErrors(page)
  await page.goto("/")
  await expect(page).toHaveTitle(/Remedium/)
  await expect(page.getByRole("link", { name: "Sign In" })).toBeVisible()
  expect(csp, csp.join("\n")).toEqual([])
})

test("sign in lands on the dashboard with i18n nav", async ({ page }) => {
  await signIn(page)
  // Nav chrome is i18n-driven (en.nav.*)
  await expect(page.getByRole("link", { name: "Prescriptions" }).first()).toBeVisible()
  await expect(page.getByRole("link", { name: "Settings" }).first()).toBeVisible()
  // Seeded low-stock remedies (Nux Vomica, Lycopodium) surface the dashboard's low-stock CTA
  await expect(page.getByText("Low stock", { exact: false }).first()).toBeVisible()
})

test("Turbo navigation across pages produces no CSP violations", async ({ page }) => {
  await signIn(page)
  const csp = trackCspErrors(page)

  await page.getByRole("link", { name: "Prescriptions" }).first().click()
  await expect(page).toHaveURL(/\/prescriptions/)
  await expect(page.getByRole("heading", { name: "Prescriptions" })).toBeVisible()

  await page.getByRole("link", { name: "Settings" }).first().click()
  await expect(page).toHaveURL(/\/settings/)
  await expect(page.getByRole("heading", { name: "Settings" })).toBeVisible()

  await page.getByRole("link", { name: "Inventory" }).first().click()
  await expect(page).toHaveURL(/\/inventory|\/$/)

  expect(csp, "Turbo navigation must not trigger CSP violations:\n" + csp.join("\n")).toEqual([])
})

test("CSP enforces nonce-only inline styles (unsafe-inline is gone)", async ({ page }) => {
  await page.goto("/")
  const result = await page.evaluate(() => {
    const nonce = document.querySelector('meta[name="csp-nonce"]')?.content || ""
    const withNonce = document.createElement("style")
    withNonce.setAttribute("nonce", nonce)
    withNonce.textContent = ".e2e-nonced{color:red}"
    document.head.appendChild(withNonce)
    const without = document.createElement("style")
    without.textContent = ".e2e-unnonced{color:blue}"
    document.head.appendChild(without)
    // .sheet is null when CSP blocks an inline <style>
    return { noncePresent: !!nonce, noncedApplied: !!withNonce.sheet, unnoncedApplied: !!without.sheet }
  })
  expect(result.noncePresent).toBe(true)
  expect(result.noncedApplied).toBe(true)   // Turbo-style nonced inline styles work
  expect(result.unnoncedApplied).toBe(false) // un-nonced inline styles are blocked
})

test("new prescription form renders (i18n) with reminder time controls", async ({ page }) => {
  await signIn(page)
  await page.goto("/prescriptions/new")
  await expect(page.getByRole("heading", { name: "New Prescription" })).toBeVisible()
  await expect(page.getByText("Granules/dose")).toBeVisible()
  await expect(page.getByText("Enable dose reminders (Telegram)")).toBeVisible()
})
