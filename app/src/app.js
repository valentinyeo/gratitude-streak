// What the phone does for the game. The page (site/index.html) asks for it as window.App.
import { Capacitor, registerPlugin } from "@capacitor/core";
import { App } from "@capacitor/app";
import { Directory, Filesystem } from "@capacitor/filesystem";
import { Haptics, ImpactStyle } from "@capacitor/haptics";
import { LocalNotifications } from "@capacitor/local-notifications";
import { Preferences } from "@capacitor/preferences";
import { player } from "./pad.js";
import privacy from "./privacy.html";

const Speech = registerPlugin("OwnSpeech");

/* ---------- the save ----------
   The game keeps its save in the web view, which the phone may empty when it runs out of room, and which can lose the last moments when the app is closed hard. So a copy goes into the app's own store. Both carry the time of the copy, and the newer one wins at the start */
const COPY = "game", STAMP = "climb-kept", PAGE = "climb-free";
const mine = (k) => k.startsWith("climb-") && k !== STAMP;
let timer = 0, copied = 0;
async function copy() {
  clearTimeout(timer); timer = 0; copied = Date.now();
  const local = Object.fromEntries(Object.keys(localStorage).filter(mine).map((k) => [k, localStorage.getItem(k)]));
  /* the phone has just emptied the web view: nothing never replaces the copy */
  if (!Object.keys(local).length) return;
  const at = Math.max(Date.now(), +(localStorage.getItem(STAMP) ?? 0) + 1);
  localStorage.setItem(STAMP, at);
  await Preferences.set({ key: COPY, value: JSON.stringify({ at, local, page: sessionStorage.getItem(PAGE) ?? "" }) });
}
/* right away, and while he types at most every 400 ms */
const keep = () => { timer ||= setTimeout(() => copy().catch(console.info), Math.max(0, Math.min(400, copied + 400 - Date.now()))); };
async function restore() {
  const { value } = await Preferences.get({ key: COPY });
  if (!value) return;
  const { at, local, page } = JSON.parse(value);
  if (at > +(localStorage.getItem(STAMP) ?? 0)) {
    for (const k of Object.keys(localStorage).filter(mine)) localStorage.removeItem(k);
    for (const [k, v] of Object.entries(local)) localStorage.setItem(k, v);
    localStorage.setItem(STAMP, at);
  }
  /* an unfinished morning page outlives the app being closed, until he lets it go */
  if (page && sessionStorage.getItem(PAGE) === null) sessionStorage.setItem(PAGE, page);
}
await restore().catch(console.info);
/* on the window, so it comes after the game's own listener, which may still save, and without waiting for a timer the phone may no longer run */
addEventListener("visibilitychange", () => { if (document.hidden) copy().catch(console.info); });

const flag = (key) => ({ get on() { return localStorage.getItem(key) !== "0"; }, flip() { localStorage.setItem(key, this.on ? "0" : "1"); keep(); } });

/* ---------- photos for the vision board: small copies in the app's own folder, named like the wish ---------- */
const FOLDER = "photos", SIDE = 900, photo = (id) => `${FOLDER}/${id}.jpg`;
const folder = await Filesystem.getUri({ directory: Directory.Data, path: FOLDER }).then(({ uri }) => Capacitor.convertFileSrc(uri), () => "");
let chooser = null;
function choose() {
  /* without a fresh tap the phone wouldn't open the photos and never say so */
  if (navigator.userActivation && !navigator.userActivation.isActive) return Promise.resolve(null);
  chooser?.remove();
  const input = chooser = Object.assign(document.createElement("input"), { type: "file", accept: "image/*", hidden: true });
  document.body.append(input);
  return new Promise((ok) => {
    input.onchange = () => ok(input.files[0] ?? null);
    input.oncancel = () => ok(null);
    input.click();
  });
}
async function small(file) {
  const url = URL.createObjectURL(file), img = new Image();
  try {
    img.src = url; await img.decode();
    const k = Math.min(1, SIDE / Math.max(img.naturalWidth, img.naturalHeight)), c = document.createElement("canvas");
    c.width = Math.max(1, Math.round(img.naturalWidth * k)); c.height = Math.max(1, Math.round(img.naturalHeight * k));
    c.getContext("2d").drawImage(img, 0, 0, c.width, c.height);
    return c.toDataURL("image/jpeg", .82).split(",")[1];
  } finally { URL.revokeObjectURL(url); }
}
async function shoot(id) {
  const file = await choose();
  if (!file) return "none";
  await Filesystem.writeFile({ directory: Directory.Data, path: photo(id), data: await small(file), recursive: true });
  return "";
}
/* photos of wishes that no longer hang on the board go */
async function sweep(ids) {
  const keepers = new Set(ids.map((id) => `${id}.jpg`)), { files } = await Filesystem.readdir({ directory: Directory.Data, path: FOLDER }).catch(() => ({ files: [] }));
  for (const { name } of files) if (!keepers.has(name)) await Filesystem.deleteFile({ directory: Directory.Data, path: `${FOLDER}/${name}` }).catch(() => {});
}

/* ---------- listening: the phone's own speech recognition, and only when it works without the internet ---------- */
const { hears } = await Speech.able().catch(() => ({ hears: false }));
let session = null;
Speech.addListener("heard", ({ text }) => { const said = text.replace(/\s+/g, " ").trim(); if (said) session?.say(said); });
Speech.addListener("over", ({ why }) => { const s = session; session = null; if (why) s?.no(new Error(why)); else s?.ok(); });
async function hear({ long, ready, say }) {
  while (session) await session.over.catch(() => {});
  const s = session = { say };
  s.over = new Promise((ok, no) => Object.assign(s, { ok, no }));
  s.over.catch(() => {});
  try { await Speech.start({ long }); } catch (e) { if (session === s) session = null; s.no(new Error(e.code ?? "Failed")); }
  if (session === s) ready();
  return s.over;
}
const hush = () => Speech.stop().catch(() => {});

/* ---------- a gentle daily reminder, off until he wants it ---------- */
const HOURS = { 8: "Every morning at 8", 13: "Every day at 1", 20: "Every evening at 8" }, WHEN = "climb-remind";
const hour = () => { const h = localStorage.getItem(WHEN); return Object.hasOwn(HOURS, h ?? "") ? +h : 0; };
async function plan() {
  await LocalNotifications.cancel({ notifications: [{ id: 1 }] });
  if (hour()) await LocalNotifications.schedule({ notifications: [{ id: 1, title: "Gratitude Streak", body: "One good thing is enough to begin", schedule: { on: { hour: hour(), minute: 0 } } }] });
}
async function remind() {
  const all = [0, ...Object.keys(HOURS).map(Number)], next = all[(all.indexOf(hour()) + 1) % all.length];
  if (next && (await LocalNotifications.requestPermissions()).display !== "granted") return false;
  localStorage.setItem(WHEN, next); keep(); await plan();
  return true;
}
/* a new phone gets the save back from a backup, but neither the reminder nor the permission for it. It only says it is on when it will really come */
if (hour()) {
  const { display } = await LocalNotifications.checkPermissions().catch(() => ({}));
  if (display !== "granted") { localStorage.setItem(WHEN, 0); keep(); }
  plan().catch(console.info);
}

/* ---------- vibrations ---------- */
const shaking = flag("climb-shake"), buzz = () => { if (shaking.on) Haptics.impact({ style: ImpactStyle.Light }).catch(() => {}); };

/* ---------- the iPhone's keyboard lies over the page, and only its plugin says how high it is. The page's own room for the line at the bottom of the screen isn't needed then ---------- */
const lift = (high) => { document.body.style.bottom = high ? `calc(${high + 8}px - env(safe-area-inset-bottom))` : ""; };
addEventListener("keyboardWillShow", (e) => lift(e.keyboardHeight));
addEventListener("keyboardWillHide", () => lift(0));

window.App = {
  keep, hears, hear, hush, shoot, sweep, privacy, remind, buzz,
  player: (ear) => player(ear, keep),
  photo: (id) => `${folder}/${id}.jpg`,
  reminder: () => HOURS[hour()] ?? "Off",
  shakes: () => shaking.on,
  shake: () => { shaking.flip(); buzz(); },
  back: (step) => App.addListener("backButton", () => { if (!step()) App.minimizeApp(); }),
};
