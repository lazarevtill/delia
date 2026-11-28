// The microphone choice (docs/specs/recording.md R41): Automatic with what it records now, the microphones Windows
// lists, a chosen one that is not connected, and the line saying the default stands in for it.
import { test } from "node:test";
import assert from "node:assert/strict";
import { choiceOf, microphoneOptions, type MicrophoneView } from "../src/lib/microphone.ts";
import { sourceState } from "../src/lib/permissions.ts";
import { S } from "../src/lib/strings.ts";

const usb = { uid: "wasapi:usb", name: "USB Microphone" };
const array = { uid: "wasapi:array", name: "Microphone Array" };

// spec: recording R41
test("Automatic comes first, naming what it records now, then each microphone Windows lists", () => {
  const view: MicrophoneView = { chosen: null, automatic: "Microphone Array", choices: [array, usb] };
  assert.deepEqual(microphoneOptions(view), [
    { value: "", label: S.microphoneAutomaticNow("Microphone Array") },
    { value: "wasapi:array", label: "Microphone Array" },
    { value: "wasapi:usb", label: "USB Microphone" },
  ]);
  assert.deepEqual(microphoneOptions({ chosen: null, automatic: null, choices: [] }), [
    { value: "", label: S.microphoneAutomatic() },
  ]);
});

// spec: recording R41
test("a chosen microphone that is not connected stays in the list, named as not connected", () => {
  const view: MicrophoneView = { chosen: usb, automatic: "Microphone Array", choices: [array] };
  assert.deepEqual(microphoneOptions(view).at(-1), {
    value: "wasapi:usb",
    label: S.microphoneNotConnected("USB Microphone"),
  });
  assert.equal(choiceOf(view, "wasapi:usb"), usb, "choosing it again keeps it");
  assert.equal(choiceOf(view, "wasapi:array"), array);
  assert.equal(choiceOf(view, ""), null, "Automatic");
  assert.equal(choiceOf(view, "wasapi:gone"), null, "a microphone no longer listed is Automatic");
});

// spec: recording R41
test("while the chosen microphone is missing, the microphone's line names the one recording instead", () => {
  const source = {
    kind: "microphone" as const,
    connected: true,
    device: "Microphone Array",
    level: 0,
    warnings: [],
    standIn: "USB Microphone",
  };
  assert.equal(sourceState(source, false), S.microphoneFallback("USB Microphone", "Microphone Array"));
  assert.equal(sourceState({ ...source, standIn: undefined }, false), "Microphone Array");
  assert.equal(sourceState({ ...source, connected: false }, false), S.recordSourceOff(), "recording nothing");
});
