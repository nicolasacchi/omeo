// @ts-check
const { test, expect } = require("@playwright/test")

const DEMO = { email: "demo@remedium.test", password: "password123" }
const PHOTO = Buffer.from(
  "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==", "base64"
)

test.use({ viewport: { width: 360, height: 740 } })

test.beforeEach(async ({ page }) => {
  page.on("dialog", (dialog) => dialog.accept())
  await page.goto("/users/sign_in")
  await page.fill('input[name="user[email]"]', DEMO.email)
  await page.fill('input[name="user[password]"]', DEMO.password)
  await page.locator('input[name="user[password]"]').press("Enter")
  await expect(page.getByRole("heading", { name: "Dashboard" })).toBeVisible()
})

async function expectToFit(page) {
  expect(await page.evaluate(() => document.documentElement.scrollWidth), page.url()).toBeLessThanOrEqual(360)
}

async function discard(page) {
  await page.getByRole("button", { name: "Discard" }).click()
  await expect(page).toHaveURL(/\/inventory$/)
}

test("an uploaded photo shows what to say to the agent", async ({ page }) => {
  await page.goto("/scans/new")
  await expectToFit(page)
  await page.setInputFiles('input[name="image"]', { name: "tray.png", mimeType: "image/png", buffer: PHOTO })
  await page.getByRole("button", { name: "Save photo" }).click()

  await expect(page.getByText(/^Read photo \d+ in Remedium$/)).toBeVisible()
  await expectToFit(page)
  const scan = new URL(page.url()).pathname

  await page.goto("/scans")
  await expect(page.locator(`a[href="${scan}"]`)).toContainText("To read")
  await expectToFit(page)

  await page.goto(scan)
  await discard(page)
})

test("the review shows how the stock changes, and follows an edit", async ({ page }) => {
  await page.goto("/settings")
  await expectToFit(page)
  await page.getByRole("link", { name: "Create a handoff" }).click()
  await page.getByLabel("Name of the agent").fill("e2e scans")
  await page.getByLabel("Read and write").check()
  await page.getByLabel("Your current password").fill(DEMO.password)
  await expectToFit(page)
  await page.getByRole("button", { name: "Create the handoff" }).click()
  await expect(page.getByRole("heading", { name: 'Handoff for "e2e scans"' })).toBeVisible()
  await expectToFit(page)

  await page.context().grantPermissions([ "clipboard-read", "clipboard-write" ])
  await page.locator("#handoff_text").press("ControlOrMeta+End")
  await page.keyboard.type("Read my new photo.")
  await page.getByRole("button", { name: "Copy the handoff" }).click()
  await expect(page.getByText("Copied. Now paste it into your agent.")).toBeVisible()
  const handoff = await page.evaluate(() => navigator.clipboard.readText())
  expect(handoff).toMatch(/Read my new photo\.$/)
  const token = handoff.match(/^rmd_\S+$/m)?.[0]
  const headers = { Authorization: `Bearer ${token}` }

  const remedies = (await (await page.request.get("/api/v1/remedies", { headers })).json()).data
  const { name, potency, scale, remaining_granules: stock } = remedies.find((remedy) => remedy.name === "Belladonna")
  const response = await page.request.post("/api/v1/scans", {
    headers, data: { items: [{ remedy_name: name, potency, scale, estimated_granules: 80 }] }
  })
  const scan = (await response.json()).data

  await page.goto(`/scans/${scan.id}`)
  await expect(page.locator("#stock_changes")).toContainText(`${stock} → ${stock + 80}`)
  await expectToFit(page)

  await page.fill('input[name="estimated_granules"]', "40")
  await page.locator('input[name="estimated_granules"]').press("Tab")
  await expect(page.locator("#stock_changes")).toContainText(`${stock} → ${stock + 40}`)
  await discard(page)

  await page.goto("/settings")
  await page.locator("#api_access div[id^=api_token_]", { hasText: "e2e scans" }).first()
    .getByRole("button", { name: "Revoke" }).click()
  await expect(page.getByText("API token revoked.")).toBeVisible()
})
