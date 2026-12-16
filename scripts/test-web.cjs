// Run against the local demo server with Node and Playwright installed.
const assert = require("node:assert/strict");
const { chromium } = require("playwright");

async function check(browser) {
    const page = await browser.newPage({ viewport: { width: 1100, height: 720 }, hasTouch: true });
    const errors = [];
    page.on("pageerror", e => errors.push(e.message));
    page.on("console", m => {
        if (m.type() === "error" || /validation error/i.test(m.text())) errors.push(m.text());
    });
    page.setDefaultTimeout(15000);
    await page.addInitScript(() => document.addEventListener("rust-glass-ready", event => {
        window.handle = event.detail;
    }, true));
    const base = process.argv[2] || "http://127.0.0.1:8080/";
    const control = label => page.locator('[data-id][aria-label="' + label + '"]:not([role=heading])').last();
    const nextFrame = () => page.evaluate(() => new Promise(resolve =>
        requestAnimationFrame(() => requestAnimationFrame(() => resolve()))));
    async function open(path) {
        await page.goto(new URL(path, base).href);
        await page.waitForFunction(() => window.handle || document.querySelector("#status p")?.textContent.includes("WebGPU"));
        assert.ok(await page.evaluate(() => !!window.handle), await page.locator("body").innerText());
    }
    async function press(label, touch = false) {
        const box = await control(label).boundingBox();
        const x = box.x + box.width / 2;
        const y = box.y + box.height / 2;
        if (touch) await page.touchscreen.tap(x, y);
        else await page.mouse.click(x, y);
        await nextFrame();
    }
    async function select(label, touch) {
        await press(label, touch);
        await page.locator('[role=tab][aria-label="' + label + '"][aria-selected=true]').first().waitFor();
    }

    await open("/");
    await select("Kreis");
    await select("Kapsel", true);
    const slider = page.locator('[role=slider]').first();
    const r = await slider.boundingBox();
    await page.mouse.move(r.x + r.width * 0.78, r.y + r.height / 2);
    await page.mouse.down();
    await nextFrame();
    await page.mouse.move(r.x + 1, r.y + r.height / 2, { steps: 10 });
    await page.mouse.up();
    await nextFrame();
    assert(Number(await slider.getAttribute("aria-valuenow")) < 0.08);
    for (const label of ["Plattensammlung", "Kontrollzentrum", "Fokuszeit", "Studiomix", "Packliste", "Glaslabor"]) {
        await select(label);
    }
    await page.setViewportSize({ width: 670, height: 433 });
    await page.waitForFunction(() => document.querySelector("canvas").width === 670);
    await select("Plattensammlung", true);
    await page.setViewportSize({ width: 390, height: 844 });
    await open("/?app=gallery#compact");
    await select("Mix", true);
    await select("Packliste", true);

    await page.setViewportSize({ width: 1180, height: 800 });
    await open("/?app=showcase");
    for (const label of ["Buttons", "Sliders & Switches", "Segments & Tabs", "Menus & Pickers",
        "Feedback", "Windows & Sheets", "Lists & Drag", "Settings", "Material Lab", "Player", "Text Fields"]) {
        await select(label);
    }
    const field = control("Name");
    await field.waitFor();
    const y = (await field.boundingBox()).y;
    const cdp = await page.context().newCDPSession(page);
    for (const [type, pos] of [["touchStart", 520], ["touchMove", 460], ["touchMove", 320], ["touchEnd", 0]]) {
        await cdp.send("Input.dispatchTouchEvent", { type, touchPoints: pos ? [{ x: 920, y: pos }] : [] });
        await nextFrame();
    }
    await page.waitForFunction(y => document.querySelector('input[aria-label="Name"]').getBoundingClientRect().y < y - 20, y);
    await page.mouse.move(900, 325);
    await page.mouse.wheel(0, -240);
    await page.waitForFunction(() => !window.handle.raf);
    await press("Name");
    await page.keyboard.press("Control+a");
    await nextFrame();
    await page.keyboard.type("Hallo");
    await nextFrame();
    assert.equal(await field.inputValue(), "Hallo");
    await field.evaluate(el => {
        for (const type of ["compositionstart", "compositionupdate", "compositionend"]) {
            el.dispatchEvent(new CompositionEvent(type, { bubbles: true, data: "é" }));
        }
    });
    await nextFrame();
    assert.equal(await field.inputValue(), "Halloé");
    await page.keyboard.press("Tab");
    await nextFrame();
    assert.equal(await page.evaluate(() => document.activeElement.type), "password");

    await page.evaluate(async () => {
        const image = document.createElement("canvas");
        image.width = image.height = 16;
        image.getContext("2d").fillRect(0, 0, 16, 16);
        const blob = await new Promise(resolve => image.toBlob(resolve));
        const dataTransfer = new DataTransfer();
        dataTransfer.items.add(new File([blob], "drop.png", { type: "image/png" }));
        document.querySelector("canvas").dispatchEvent(new DragEvent("drop", { dataTransfer }));
    });
    await control("Dropped image").waitFor();
    await page.evaluate(() => window.handle.destroy());
    assert.equal(await page.locator("[data-id]").count(), 0);
    assert.deepEqual(errors, []);
    console.log("WebGPU gallery, compact layout, showcase, input, file drop and teardown passed.");
}

(async () => {
    const browser = await chromium.launch({ channel: process.env.CHROME_CHANNEL || "chrome" });
    try {
        await check(browser);
    } finally {
        await browser.close();
    }
})().catch(error => {
    console.error(error);
    process.exitCode = 1;
});
