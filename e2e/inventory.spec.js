// @ts-check
const { test, expect } = require("@playwright/test")

const DEMO = { email: "demo@remedium.test", password: "password123" }

async function csrfHeaders(page) {
  return { "X-CSRF-Token": await page.locator('meta[name="csrf-token"]').getAttribute("content") }
}

const card = (page, name) => page.locator("#inventory h3", { hasText: name })

// The family's phone: a narrow screen, where the list is long.
test.use({ viewport: { width: 360, height: 740 } })

/** @type {string[]} */
let created = []

// Enough remedies for a second page, removed again after each test.
test.beforeEach(async ({ page }) => {
  await page.goto("/users/sign_in")
  await page.fill('input[name="user[email]"]', DEMO.email)
  await page.fill('input[name="user[password]"]', DEMO.password)
  await page.locator('input[name="user[password]"]').press("Enter")
  await expect(page.getByRole("heading", { name: "Dashboard" })).toBeVisible()

  await page.goto("/inventory")
  const headers = await csrfHeaders(page)
  created = []
  for (let i = 10; i < 35; i++) {
    const response = await page.request.post("/inventory", {
      headers,
      form: {
        "remedy[name]": `Zz Testremedy ${i}`, "remedy[potency]": "30", "remedy[scale]": "CH", "remedy[total_granules]": "80"
      }
    })
    expect(response.url()).toMatch(/\/inventory\/\d+$/)
    created.push(response.url())
  }
  await page.goto("/inventory")
})

test.afterEach(async ({ page }) => {
  await page.goto("/inventory")
  const headers = await csrfHeaders(page)
  for (const url of created) await page.request.delete(url, { headers, maxRedirects: 0 })
})

test("typing searches every page and keeps the search on back and reload", async ({ page }) => {
  await expect(card(page, "Testremedy 34")).toHaveCount(0)

  const box = page.getByRole("searchbox")
  await box.pressSequentially("testremedy 34")
  await expect(card(page, "Testremedy 34")).toBeVisible()
  await expect(page.locator("#inventory h3")).toHaveCount(1)
  await expect(page).toHaveURL(/q=testremedy\+34/)
  await expect(box).toBeFocused()

  await page.reload()
  await expect(box).toHaveValue("testremedy 34")
  await expect(page.locator("#inventory h3")).toHaveCount(1)

  await card(page, "Testremedy 34").click()
  await expect(page.getByRole("heading", { level: 1, name: "Zz Testremedy 34" })).toBeVisible()
  await page.goBack()
  await expect(box).toHaveValue("testremedy 34")
  await expect(page.locator("#inventory h3")).toHaveCount(1)
})

test("the pager scrolls to the top of the list, back returns to the first page", async ({ page }) => {
  const first = await page.locator("#inventory h3").first().innerText()
  await page.locator(".pagy").getByRole("link", { name: "2", exact: true }).click()

  await expect(page).toHaveURL(/page=2/)
  await expect(card(page, "Testremedy 34")).toBeVisible()
  await expect(page.locator("#inventory h3").first()).toBeInViewport()

  await page.goBack()
  await expect(page).not.toHaveURL(/page=2/)
  await expect(page.locator("#inventory h3").first()).toHaveText(first)
})

test("the inventory pages fit a narrow screen", async ({ page }) => {
  for (const url of ["/inventory", "/inventory/new", created[0], `${created[0]}/edit`, "/shopping-list"]) {
    await page.goto(url)
    expect(await page.evaluate(() => document.documentElement.scrollWidth), url).toBeLessThanOrEqual(360)
  }
})
