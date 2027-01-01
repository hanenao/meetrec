// Plays the two-track recording once: the bars light up as time passes, and each utterance appears when it ends.
const tracks = document.getElementById("tracks");
const replay = tracks.querySelector(".replay");
const reducedMotion = matchMedia("(prefers-reduced-motion: reduce)");

const LENGTH = 14; // seconds
const utterances = [
  { track: "self", start: 0.4, end: 3.1 },
  { track: "other", start: 3.6, end: 7.6 },
  { track: "other", start: 8.1, end: 10.9 },
  { track: "self", start: 11.4, end: 13.4 },
];

const count = innerWidth < 640 ? 52 : 110;
const bars = [];
for (const lane of tracks.querySelectorAll(".lane")) {
  const box = lane.querySelector(".bars");
  for (let i = 0; i < count; i++) {
    const time = (i / count) * LENGTH;
    const spoken = utterances.find((u) => u.track === lane.dataset.track && time >= u.start && time <= u.end);
    const bar = document.createElement("i");
    // A fixed wave, so the picture is the same on every visit.
    const level = spoken ? 0.22 + 0.78 * Math.abs(Math.sin(i * 1.7) * 0.6 + Math.sin(i * 0.63) * 0.4) : 0;
    bar.style.setProperty("--h", level.toFixed(2));
    box.append(bar);
    bars.push({ bar, time });
  }
}

const lines = [...tracks.querySelectorAll(".lines li")];
let timer = 0;

function show(seconds) {
  for (const { bar, time } of bars) bar.classList.toggle("on", time <= seconds);
  lines.forEach((line, i) => line.classList.toggle("said", utterances[i].end <= seconds));
}

function finish() {
  clearInterval(timer);
  show(LENGTH);
  tracks.classList.remove("playing");
  replay.hidden = reducedMotion.matches;
}

function play() {
  clearInterval(timer);
  tracks.classList.add("playing");
  const began = performance.now();
  // An interval also runs while the page is not being drawn, so the text never stays hidden.
  timer = setInterval(() => {
    const seconds = ((performance.now() - began) / 1000) * 1.6;
    if (seconds >= LENGTH) finish();
    else show(seconds);
  }, 40);
}

function isInView() {
  const box = tracks.getBoundingClientRect();
  return box.top < innerHeight - Math.min(box.height * 0.35, 200) && box.bottom > 0;
}

replay.addEventListener("click", play);

if (reducedMotion.matches) {
  finish();
} else {
  show(0);
  tracks.classList.add("playing");
  const start = () => {
    if (!isInView()) return;
    removeEventListener("scroll", start);
    removeEventListener("resize", start);
    play();
  };
  addEventListener("scroll", start, { passive: true });
  addEventListener("resize", start);
  start();
}

for (const button of document.querySelectorAll("[data-copy]")) {
  if (!navigator.clipboard) continue;
  button.hidden = false;
  button.addEventListener("click", async () => {
    try {
      await navigator.clipboard.writeText(document.getElementById(button.dataset.copy).textContent);
      button.textContent = "コピーしました";
    } catch {
      button.textContent = "コピーできません";
    }
    setTimeout(() => (button.textContent = "コピー"), 2000);
  });
}
