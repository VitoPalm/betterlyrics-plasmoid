#!/usr/bin/env node

const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

const servicePath = path.join(__dirname, "..", "contents", "ui", "LyricsService.js");
const source = fs.readFileSync(servicePath, "utf8").split("\n").slice(1).join("\n");
const context = { console };
vm.createContext(context);
vm.runInContext(source, context, { filename: servicePath });

const repeated = context.parseLRC(
    "[offset:+100]\n[00:01.00][00:03.00]Hello & goodbye",
    5000
);
assert.equal(repeated.length, 2);
assert.deepEqual(Array.from(repeated, line => line.startTimeMs), [1100, 3100]);

const enhanced = context.parseLRC(
    "[00:01.00][00:03.00]<00:01.00>Hello <00:01.50>world",
    6000
);
assert.equal(enhanced[0].parts[1].startTimeMs, 1500);
assert.equal(enhanced[1].parts[1].startTimeMs, 3500);

const ttml = context.parseTTML(
    '<tt><body><p begin="1s" end="2s"><span begin="1s" end="2s">A &amp; B &#x1f3b5;</span></p></body></tt>',
    3000
);
assert.equal(ttml[0].words, "A & B 🎵");

const styledTtml = context.parseTTML(
    '<tt><body><p begin="1s" end="2s"><span>Styled</span> text</p></body></tt>',
    3000
);
assert.equal(styledTtml[0].words, "Styled text");
assert.equal(styledTtml[0].parts.length, 0);

const nestedTtml = context.parseTTML(
    '<tt><body><p begin="1s" end="3s">Lead <span role="x-bg"><span begin="1.5s" end="2s">(back,</span> '
    + '<span begin="2s" end="2.5s">ground)</span></span></p></body></tt>',
    4000
);
assert.equal(nestedTtml[0].words, "Lead (back, ground)");
assert.equal(nestedTtml[0].words.includes("span"), false);

const plain = context.parsePlainLyrics("[ar:Metadata]\nActual line", 4000);
assert.equal(plain.length, 1);
assert.equal(plain[0].words, "Actual line");

assert.equal(context.extractVideoId("https://youtu.be/dQw4w9WgXcQ"), "dQw4w9WgXcQ");
assert.equal(context.extractVideoId("https://www.youtube.com/shorts/dQw4w9WgXcQ"), "dQw4w9WgXcQ");
assert.equal(context.cleanArtist("Tyler, The Creator"), "Tyler, The Creator");
assert.equal(context.containsNonLatin("Hello 🎵"), false);
assert.equal(context.containsNonLatin("世界"), true);
assert.equal(context.containsNonLatin("Привет"), true);

assert.equal(context.cleanLyricText("A &lt;span&gt;line&lt;/span&gt;/span>", true), "A line");
assert.equal(context.adjustedPositionMs(10000, 250), 9750); // positive = later
assert.equal(context.adjustedPositionMs(10000, -250), 10250); // negative = earlier
assert.equal(context.reconcilePositionMs(10000, 9900, 45, 1200), 9955);
assert.equal(context.reconcilePositionMs(10000, 7000, 45, 1200), 7000); // seek
assert.equal(context.isWholeSecondSample(45000), true);
assert.equal(context.isWholeSecondSample(45250), false);

assert.equal(context.currentTimingOffsetMs(undefined, 0), 0); // untouched legacy default
assert.equal(context.currentTimingOffsetMs(-150, 0), 0);
assert.equal(context.currentTimingOffsetMs(-300, 0), 300);
assert.equal(context.currentTimingOffsetMs(150, 1), 0); // migrated default
assert.equal(context.currentTimingOffsetMs(-100, 1), -100); // chosen value
assert.equal(context.currentTimingOffsetMs(150, 2), 150);

// Drive the clock exactly as main.qml does: a value is signalled only when it
// changed, otherwise it is confirmed by the next request.
function runClock(truth, { seconds, phase = 0, step = 1, latency = 2, sampleOf = p => Math.floor(p / 1000) * 1000,
                           clock = context.createPositionClock(), start = 1.8e12 }) {
    let requestedAt = 0, cached = -1, polls = 0;
    const errors = [];
    let next = start + phase, acquiring = true;
    for (let now = start + phase; now < start + seconds * 1000; now += step) {
        if (now >= next) {
            if (requestedAt) context.observeClockSample(clock, cached, requestedAt, now);
            requestedAt = now;
            polls++;
            const sample = sampleOf(truth(now + latency / 2 - start));
            if (sample !== cached) {
                cached = sample;
                context.observeClockSample(clock, cached, requestedAt, now + latency);
            }
            acquiring = !clock.locked;
            next = now + (acquiring ? 40 : context.nextClockProbeDelayMs(clock, now));
        }
        errors.push([now - start, context.clockPositionMs(clock, now) - truth(now - start)]);
    }
    return { errors, polls, clock,
             worst: (from, to = Infinity) => Math.max(...errors.filter(([t]) => t >= from && t < to).map(([, e]) => Math.abs(e))) };
}
// Track start recorded from Zen over Bluetooth: 0 is held while buffering, and
// at ~5.4 s the player moves its own clock back by 186 ms.
const zenStart = t => t < 1267 ? 0 : t < 5400 ? t - 1267 : t - 1453;
for (const phase of [0, 7, 13, 21, 34, 39]) {
    const run = runClock(zenStart, { seconds: 60, phase });
    assert.ok(run.worst(2400, 5400) <= 30, `locks after buffering (${run.worst(2400, 5400)})`);
    assert.ok(run.worst(9500) <= 30, `follows the player's correction (${run.worst(9500)})`);
    assert.ok(run.polls < 170, `returns to 1 Hz polling (${run.polls})`);
}
// Seek, slow D-Bus replies, playback rate and joining mid-song.
assert.ok(runClock(t => t < 20000 ? 33400 + t : 120000 + t, { seconds: 40 }).worst(24000) <= 30);
assert.ok(runClock(t => 33400 + t, { seconds: 30, latency: 30 }).worst(2000) <= 40);
{
    const clock = context.createPositionClock();
    context.setClockRate(clock, 1.5, 1.8e12);
    assert.ok(runClock(t => 33400 + t * 1.5, { seconds: 30, clock }).worst(2000) <= 45);
}
// Mid-song metadata refresh keeps the estimate instead of jumping.
{
    const run = runClock(t => 33400 + t, { seconds: 5 });
    context.unlockClock(run.clock);
    context.observeClockSample(run.clock, 38000, 1.8e12 + 5000, 1.8e12 + 5001);
    assert.ok(Math.abs(context.clockPositionMs(run.clock, 1.8e12 + 5001) - 38401) <= 30);
}
// Sub-second players are followed directly, including an initial exact 0.
assert.ok(runClock(t => t, { seconds: 30, sampleOf: p => p }).worst(100) <= 5);

const timeline = [
    { startTimeMs: 1000, durationMs: 1500 },
    { startTimeMs: 2000, durationMs: 1000 }
];
assert.equal(context.nextTimelineDelayMs(timeline, 0, 1500, 1), 500); // overlapping next line
assert.equal(context.nextTimelineDelayMs(timeline, 0, 1500, 2), 250); // playback rate
assert.equal(context.nextTimelineDelayMs(timeline, 1, 3000, 1), 0); // no further work
assert.equal(context.nextTimelineDelayMs(
    [{ startTimeMs: 0, durationMs: 3000, isInstrumental: true }], 0, 100, 1
), 900); // next instrumental dot

const enriched = { lines: [{ words: "世界" }, { words: "Hello" }] };
assert.equal(context.applyRomanizations(enriched, [{ index: 0, text: "世界" }], ["shì jiè"]), true);
assert.equal(enriched.lines[0].romanization, "shì jiè");
assert.equal(context.applyRomanizations(enriched, [{ index: 1, text: "Hello" }], ["hello"]), false);

const picked = context.chooseBestSearchResult([
    { trackName: "Song", artistName: "Artist", duration: 100, syncedLyrics: "wrong" },
    { trackName: "Song", artistName: "Artist", duration: 201, syncedLyrics: "right" }
], "Song", "Artist", 200, true);
assert.equal(picked.syncedLyrics, "right");

console.log("LyricsService tests passed");
