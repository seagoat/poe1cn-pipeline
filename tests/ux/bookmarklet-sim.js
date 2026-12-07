// Offline simulation of the generated PoE1 CN browser-export bookmarklet.
// Owner: ux-dev. ASCII only.
//
// Usage:
//   node tests/ux/bookmarklet-sim.js <bookmarklet.js>
//
// The bookmarklet JavaScript is extracted from the generated HTML page by
// tests/ux/run-tests.ps1 and passed here. This runner stubs fetch + a minimal
// DOM, clicks the "start export" button and prints one machine readable line:
//   RESULT:<json>
// The PowerShell test asserts on the JSON. Nothing here touches the network.
"use strict";

const fs = require("fs");
const vm = require("vm");

const jsPath = process.argv[2];
if (!jsPath) {
    console.log("RESULT:" + JSON.stringify({ Errors: ["missing script path argument"] }));
    process.exit(0);
}
const code = fs.readFileSync(jsPath, "utf8");

const result = {
    Errors: [],
    AlertsBase64: [],
    FetchCalls: [],
    Downloads: []
};

const TAB_COUNT = 3;
const characters = [{ name: "Hero", level: 90, class: "Witch", league: "S31" }];

function jsonResponse(data) {
    return Promise.resolve({
        ok: true,
        status: 200,
        headers: { get: function () { return "application/json; charset=utf-8"; } },
        json: function () { return Promise.resolve(data); }
    });
}

function fetchStub(url, options) {
    const method = (options && options.method) ? options.method : "GET";
    const body = (options && options.body) ? options.body : "";
    let path = String(url);
    const origin = "https://poe.game.qq.com";
    if (path.indexOf(origin) === 0) { path = path.substring(origin.length); }
    result.FetchCalls.push({ Method: method, Path: path, HasBody: body.length > 0 });
    if (path.indexOf("/api/profile") === 0) { return jsonResponse({ name: "acct#1234" }); }
    if (path.indexOf("/character-window/get-characters") === 0) { return jsonResponse(characters); }
    if (path.indexOf("/character-window/get-items") === 0) {
        return jsonResponse({ items: [{ inventoryId: "MainInventory" }], character: characters[0] });
    }
    if (path.indexOf("/character-window/get-passive-skills") === 0) {
        return jsonResponse({ hashes: [1, 2, 3], items: [] });
    }
    if (path.indexOf("/character-window/get-stash-items") === 0) {
        const params = new URLSearchParams(body);
        const tabIndex = Number(params.get("tabIndex"));
        return jsonResponse({
            numTabs: TAB_COUNT,
            tabs: [{ i: 0, n: "t0" }],
            items: tabIndex === 0 ? [] : [{ inventoryId: "Stash" + (tabIndex + 1) }]
        });
    }
    return Promise.reject(new Error("unexpected url " + url));
}

const elements = [];

function removeChildFromParent(node) {
    if (!node.parentNode) { return; }
    const siblings = node.parentNode.children;
    const index = siblings.indexOf(node);
    if (index >= 0) { siblings.splice(index, 1); }
    node.parentNode = null;
}

function makeElement(tag) {
    const element = {
        tagName: String(tag).toUpperCase(),
        style: { cssText: "" },
        children: [],
        attributes: {},
        textContent: "",
        value: "",
        disabled: false,
        parentNode: null,
        onclick: null,
        href: "",
        download: "",
        appendChild: function (child) {
            this.children.push(child);
            child.parentNode = this;
            if (this.tagName === "SELECT" && this.children.length === 1) { this.value = child.value; }
            return child;
        },
        append: function () {
            for (let index = 0; index < arguments.length; index++) { this.appendChild(arguments[index]); }
        },
        remove: function () { removeChildFromParent(this); },
        getAttribute: function (name) {
            return this.attributes[name] !== undefined ? this.attributes[name] : null;
        },
        setAttribute: function (name, value) { this.attributes[name] = String(value); },
        addEventListener: function () { },
        select: function () { },
        focus: function () { }
    };
    if (element.tagName === "A") {
        element.click = function () {
            result.Downloads.push({ Name: element.download, Href: element.href });
        };
    }
    elements.push(element);
    return element;
}

const bodyStub = {
    children: [],
    appendChild: function (child) { this.children.push(child); child.parentNode = this; return child; },
    removeChild: removeChildFromParent
};

const documentStub = {
    body: bodyStub,
    createElement: function (tag) { return makeElement(tag); },
    getElementById: function () { return null; },
    createTextNode: function (text) { return { textContent: String(text) }; }
};

let blobParts = null;
function BlobStub(parts) { blobParts = parts; this.parts = parts; }
const urlStub = {
    createObjectURL: function () { return "blob:offline-test"; },
    revokeObjectURL: function () { }
};

const sandbox = {
    console: console,
    alert: function (message) { result.AlertsBase64.push(Buffer.from(String(message), "utf8").toString("base64")); },
    fetch: fetchStub,
    document: documentStub,
    Blob: BlobStub,
    URL: urlStub,
    atob: atob,
    TextDecoder: TextDecoder,
    URLSearchParams: URLSearchParams,
    Date: Date,
    JSON: JSON,
    Promise: Promise,
    Error: Error,
    String: String,
    Number: Number,
    Object: Object,
    Array: Array,
    Uint8Array: Uint8Array,
    decodeURIComponent: decodeURIComponent,
    setTimeout: function (callback) {
        try { callback(); } catch (error) { result.Errors.push("SETTIMEOUT:" + error.message); }
    }
};
sandbox.window = sandbox;
sandbox.globalThis = sandbox;

let finished = false;
function finish() {
    if (finished) { return; }
    finished = true;
    try {
        const buttons = elements.filter(function (element) { return element.tagName === "BUTTON"; });
        result.ButtonCount = buttons.length;
        let bundle = null;
        if (blobParts && blobParts.length > 0) {
            try { bundle = JSON.parse(blobParts[0]); } catch (error) { result.Errors.push("BUNDLE-JSON:" + error.message); }
        }
        result.BundlePresent = bundle !== null;
        if (bundle !== null) {
            result.Schema = bundle.schema;
            result.Character = bundle.character;
            result.AccountName = bundle.accountName;
            result.League = bundle.league;
            result.Realm = bundle.realm;
            result.CapturedAt = bundle.capturedAt;
            const responseKeys = bundle.responses ? Object.keys(bundle.responses) : [];
            result.ResponseKeys = responseKeys;
            result.StashPageKeys = responseKeys.filter(function (key) {
                return key.indexOf("stash_tab_") === 0;
            }).sort();
            result.HasStashTabs = responseKeys.indexOf("stash_tabs") >= 0;
        }
        result.FetchCount = result.FetchCalls.length;
        result.StashFetchCount = result.FetchCalls.filter(function (call) {
            return call.Path.indexOf("/character-window/get-stash-items") === 0;
        }).length;
        result.Calls = result.FetchCalls.map(function (call) {
            return call.Method + " " + call.Path;
        });
        result.DownloadCount = result.Downloads.length;
        result.FileName = result.Downloads.length > 0 ? result.Downloads[0].Name : null;
        result.LastAlert = result.AlertsBase64.length > 0 ? result.AlertsBase64[result.AlertsBase64.length - 1] : null;
    } catch (error) {
        result.Errors.push("INSPECT:" + error.message);
    }
    console.log("RESULT:" + JSON.stringify(result));
    process.exit(0);
}

try {
    vm.createContext(sandbox);
    vm.runInContext(code, sandbox, { filename: "bookmarklet.js" });
} catch (error) {
    result.Errors.push("EVAL:" + error.message);
    finish();
}

function clickStartButton(attempt) {
    const buttons = elements.filter(function (element) { return element.tagName === "BUTTON"; });
    if (buttons.length < 2) {
        if (attempt < 200) {
            setTimeout(function () { clickStartButton(attempt + 1); }, 5);
            return;
        }
        result.Errors.push("start button not found (button count " + buttons.length + ")");
        finish();
        return;
    }
    const startButton = buttons[buttons.length - 1];
    let clickResult = null;
    try { clickResult = startButton.onclick(); } catch (error) { result.Errors.push("CLICK:" + error.message); }
    if (clickResult && typeof clickResult.then === "function") {
        clickResult.then(finish, function (error) {
            result.Errors.push("CLICK-ASYNC:" + error.message);
            finish();
        });
    } else {
        finish();
    }
}

clickStartButton(0);

setTimeout(function () {
    result.Errors.push("TIMEOUT");
    finish();
}, 4000);

