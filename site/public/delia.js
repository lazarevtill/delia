// The made-up call at the top of the page. It plays once by itself, unless the reader asked for less motion, and again on
// a click. She moves as docs/brand/motion.md says: the wave is her bottom edge, one turn when the note is ready, a blink.
import { bodyWithWave, SCRIPT } from "./call.js";

const motionPreference = "(prefers-reduced-motion: reduce)";
const reduceMotion = () => matchMedia(motionPreference).matches;
const call = document.querySelector("#call");
const note = document.querySelector("#note");
const button = document.querySelector("#record");
const label = button.querySelector("span");
const lines = [...call.querySelectorAll(".lines li")];
const shapes = call.querySelectorAll(".shape");
const eyes = call.querySelector(".eyes");
const delia = call.querySelector(".delia");

let timers = [];
let speaking = false;
let waveFrame;
let blinkTimer;
let motionAllowed;

const look = (x, y = 0) => (eyes.style.transform = `translate(${x}px, ${y}px)`);
const draw = (level) => shapes.forEach((shape) => shape.setAttribute("d", bodyWithWave(level)));

/** Her bottom edge while somebody speaks: a level that rises and falls as a voice does, then settles flat. */
function wave() {
  let level = 0;
  const frame = (now) => {
    const voice = speaking ? 0.55 + 0.3 * Math.sin(now / 130) + 0.25 * Math.sin(now / 71) : 0;
    level += (voice - level) * 0.16;
    draw(level);
    waveFrame = requestAnimationFrame(frame);
  };
  waveFrame = requestAnimationFrame(frame);
}

function play() {
  const animate = !reduceMotion();
  call.classList.remove("finished");
  call.dataset.state = "playing";
  note.classList.add("empty");
  label.textContent = "Stop";
  lines.forEach((line) => line.classList.remove("said", "found"));
  if (location.hash.startsWith("#line-")) {
    history.replaceState(null, "", location.pathname);
  }
  for (const { line, at, until } of SCRIPT) {
    timers.push(
      setTimeout(() => {
        // A web view can apply the new preference before notifying an existing media query.
        if (animate && reduceMotion()) {
          updateMotion();
          return;
        }
        lines[line].classList.add("said");
        if (animate) look(lines[line].classList.contains("mine") ? -4 : 4);
        speaking = true;
      }, at),
      setTimeout(() => (speaking = false), until),
    );
  }
  timers.push(setTimeout(stop, SCRIPT.at(-1).until + 900));
  if (animate) wave();
}

function stop() {
  timers.forEach(clearTimeout);
  timers = [];
  cancelAnimationFrame(waveFrame);
  draw(0);
  speaking = false;
  look(0);
  call.dataset.state = "ready";
  call.classList.add("finished");
  note.classList.remove("empty");
  label.textContent = "Play it again";
}

button.hidden = false;
button.addEventListener("click", () => (call.dataset.state === "playing" ? stop() : play()));

// A time in the note shows its line, as in the app. The link itself still works without this.
note.addEventListener("click", (event) => {
  const time = event.target.closest(".time");
  if (time === null) {
    return;
  }
  event.preventDefault();
  const line = document.querySelector(time.hash);
  lines.forEach((other) => other.classList.toggle("found", other === line));
  line.tabIndex = -1;
  line.focus({ preventScroll: true });
  line.scrollIntoView({ block: "center", behavior: reduceMotion() ? "auto" : "smooth" });
});

function updateMotion() {
  clearTimeout(blinkTimer);
  delia.classList.remove("blink");
  motionAllowed = !reduceMotion() && !document.hidden;
  if (!motionAllowed) {
    if (call.dataset.state === "playing") stop();
    else look(0);
    return;
  }
  blinkTimer = setTimeout(() => {
    if (reduceMotion() || document.hidden) return updateMotion();
    delia.classList.add("blink");
    blinkTimer = setTimeout(updateMotion, 140);
  }, 3000 + Math.random() * 4000);
}
matchMedia(motionPreference).addEventListener("change", updateMotion);
document.addEventListener("visibilitychange", updateMotion);
updateMotion();

// Between calls she looks at the pointer.
addEventListener("pointermove", ({ clientX, clientY, pointerType }) => {
  if (pointerType !== "mouse" || !motionAllowed || call.dataset.state === "playing") {
    return;
  }
  const box = delia.getBoundingClientRect();
  const dx = clientX - (box.left + box.width / 2);
  const dy = clientY - (box.top + box.height * 0.56);
  const far = Math.max(Math.hypot(dx, dy), box.width / 2);
  look((dx / far) * 5, (dy / far) * 3);
});

if (motionAllowed && location.hash === "") {
  play();
}
