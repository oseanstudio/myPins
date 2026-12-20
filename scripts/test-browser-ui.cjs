// SPDX-License-Identifier: AGPL-3.0-or-later
// From the checkout root with Playwright and its three browser engines installed:
// node scripts/test-browser-ui.cjs
const { chromium, firefox, webkit } = require("playwright");
const assert = require("node:assert/strict");
const read = (path) => require("node:fs").readFileSync(path, "utf8");

async function check(engine, test) {
  const browser = await engine.launch({ headless: true });
  try {
    const page = await browser.newPage({
      viewport: { width: 370, height: 600 },
    });
    const errors = [];
    page.on("pageerror", (error) => errors.push(error.message));
    await test(page);
    assert.deepEqual(errors, []);
    console.log(engine.name(), test.name, "passed");
  } finally {
    await browser.close();
  }
}

async function quickSaveFeed(page) {
  await page.route("**/*", (r) =>
    r.fulfill({
      contentType: "text/html",
      body: '<article><a href="/artist/status/123?a">Post</a><div role="group"></div><img src="https://images.example/pic.jpg" width="80" height="80"></article>',
    }),
  );
  await page.goto("https://x.com/test");
  await page.addScriptTag({
    content: read("Browser/tools.js").replaceAll(
      "location.href = destination",
      "window.captured = destination",
    ),
  });
  assert(await page.evaluate(() => quickSave()));
  await page.getByText("Save to myPins").click();
  assert.equal(
    new URL(await page.evaluate(() => window.captured)).searchParams.get("url"),
    "https://x.com/artist/status/123",
  );
  await page.locator("img").click({ modifiers: ["Alt"] });
  assert.equal(new URL(await page.evaluate(() => window.captured)).searchParams.get("url"), "https://images.example/pic.jpg");
  await page.evaluate(() => {
    window.captured = null;
    document.querySelector("img").dispatchEvent(new MouseEvent("click", { bubbles: true, altKey: true }));
  });
  assert.equal(await page.evaluate(() => window.captured), null);
  await page.locator("img").click({ button: "right", modifiers: ["Alt"] });
  const target = new URL(await page.evaluate(() => window.captured));
  assert.equal(
    target.searchParams.get("url"),
    "https://images.example/pic.jpg",
  );
  assert.equal(
    target.searchParams.get("source"),
    "https://x.com/artist/status/123",
  );
  await page.evaluate(() => {
    window.captured = null;
    const article = document.querySelector("article");
    article.insertAdjacentHTML("afterbegin", '<a href="/someone/status/999">Quote</a><button aria-label="Share">Share</button>');
    article.querySelector('a[href*="123"]').innerHTML="<time>Today</time>";
    article.querySelector("button").onclick=()=>document.body.insertAdjacentHTML("beforeend",'<div role="menu"></div>');
  });
  await page.getByRole("button", {name:"Share",exact:true}).click();
  await page.getByRole("menuitem", {name:"Save to myPins"}).click();
  assert.equal(new URL(await page.evaluate(()=>window.captured)).searchParams.get("url"),"https://x.com/artist/status/123");
  const bounds = await page.locator("img").boundingBox();
  await page.locator("img").evaluate(img => {
    img.style.pointerEvents = "none";
    img.src = "https://images.example/behind.jpg";
    const a = document.createElement("a");
    a.href = "/unrelated";
    const r = img.getBoundingClientRect();
    a.style.cssText = "position:fixed;inset:"+r.top+"px auto auto "+r.left+"px;width:80px;height:80px";
    document.body.append(a);
  });
  await page.keyboard.down("Alt");
  await page.mouse.click(bounds.x+15,bounds.y+15,{button:"right"});
  await page.keyboard.up("Alt");
  assert.equal(new URL(await page.evaluate(()=>window.captured)).searchParams.get("url"),"https://images.example/behind.jpg");
  await page.evaluate(() => {
    document.body.insertAdjacentHTML("beforeend",'<div id="poster" style="width:60px;height:60px;background-image:url(https://images.example/css.jpg)"></div>');
  });
  await page.locator("#poster").click({button:"right",modifiers:["Alt"]});
  assert.equal(new URL(await page.evaluate(()=>window.captured)).searchParams.get("url"),"https://images.example/css.jpg");
  await page.evaluate(() =>
    document.body.insertAdjacentHTML(
      "beforeend",
      '<article><a href="/artist/status/456">Two</a></article>',
    ),
  );
  await page.getByText("Save to myPins").nth(1).waitFor({ timeout: 2000 });
  await page.keyboard.press("Escape");
  assert.equal(await page.getByText("Save to myPins").count(), 0);
  assert.equal(await page.locator("button[aria-label=Share]").count(), 1);
}

async function selectionAndCrop(page) {
  await page.route(/^https?:/, (route) => route.abort());
  await page.addInitScript(() => {
    const sent = (window.sent = []);
    // Isolate clipboard writes in the fixture.
    Object.defineProperty(navigator, "clipboard", {value:{
      writeText: async value => { window.shot = value; },
      write: async ([item]) => {
        window.shot = await (await item.getType("text/plain")).text();
        window.png = (await item.getType("image/png")).size;
      }
    }});
    const c = document.createElement("canvas");
    c.width = 400;
    c.height = 300;
    const ctx = c.getContext("2d");
    ctx.fillStyle = "orange";
    ctx.fillRect(0, 0, 400, 300);
    window.pic = c.toDataURL();
    window.browser = {
      tabs: {
        captureVisibleTab: async () => window.pic,
        create: async ({ url }) => sent.push(url),
        query: async () => [{ id: 12, url: "https://example.test/" }],
      },
      scripting: {
        executeScript: async () => [
          {
            result: [
              {
                url: "https://example.test/pic.png",
                kind: "image",
                label: "Ink",
                size: 1500,
              },
              {
                url: "https://example.test/test.mp4",
                kind: "video",
                label: "Movie",
              },
              { url: "data:text/plain,no", kind: "image", label: "Hidden" },
            ],
          },
        ],
      },
    };
  });
  await page.goto(
    require("node:url").pathToFileURL(process.cwd() + "/Browser/picker.html")
      .href,
  );
  await page.waitForSelector("#grid button", { timeout: 3000 });
  assert.equal(await page.locator("#grid button").count(), 2);
  await page.selectOption("#filter", "video");
  await page.click("#pick");
  await page.click("#save");
  assert.equal(
    new URL(await page.evaluate(() => sent[0])).searchParams.get("url"),
    "https://example.test/test.mp4",
  );
  await page.selectOption("#filter", "large");
  assert.equal(await page.isDisabled("#save"), true);
  await page.click("#pick");
  await page.click("#save");
  assert.equal(
    new URL(await page.evaluate(() => sent[1])).searchParams.get("url"),
    "https://example.test/pic.png",
  );
  await page.evaluate(() => {
    window.browser.scripting.executeScript = async () => [
      { result: { height: 300, view: 300 } },
    ];
  });
  await page.click("#shot");
  await page.locator("#image").waitFor({ timeout: 3000 });
  const crop = await page.locator("#image").boundingBox();
  await page.mouse.move(crop.x + 5, crop.y + 5);
  await page.mouse.down();
  await page.mouse.move(crop.x + 105, crop.y + 105, { steps: 4 });
  assert.equal(await page.isVisible("#region"),true);
  await page.mouse.up();
  assert.equal(await page.isVisible("#region"),false);
  const dims = await page
    .locator("#image")
    .evaluate((c) => [c.width, c.height]);
  assert(dims[0] > 90 && dims[0] < 140 && dims[1] > 90 && dims[1] < 140);
  await page.click("#saveShot");
  await page.waitForFunction(() => window.sent.length === 3, null, {timeout: 3000});
  const shot = await page.evaluate(() => ({request: sent[2], text: window.shot, size: window.png}));
  const request = new URL(shot.request);
  assert.equal(request.host,"screenshot");
  assert.equal(request.searchParams.get("url"),"https://example.test/");
  assert.equal(request.searchParams.get("imageDigest"),require("node:crypto").createHash("sha256").update(shot.text).digest("hex"));
  const bytes = Buffer.from(shot.text.split(",")[1],"base64");
  assert.deepEqual([bytes.readUInt32BE(16), bytes.readUInt32BE(20)],dims);
  if (shot.size !== undefined) assert(shot.size > 0);
  await page.click("#reset");
  assert.equal(await page.locator("#image").evaluate((c) => c.width), 400);
  await page.click("#close");
  assert.equal(await page.isVisible("#grid"), true);
  assert(
    await page.evaluate(
      () => document.documentElement.scrollWidth <= innerWidth,
    ),
  );
}

(async () => {
  for (const engine of [chromium, firefox, webkit]) {
    await check(engine, quickSaveFeed);
    await check(engine, selectionAndCrop);
  }
})().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});
