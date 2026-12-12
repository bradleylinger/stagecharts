import assert from "node:assert/strict";
import { test } from "node:test";
import { deflateRawSync, deflateSync, gzipSync } from "node:zlib";
import { largeBody } from "@/lib/api";

test("Send to band bodies: gzip, deflate (zlib or raw) and plain", async () => {
  const json = JSON.stringify({ format: 1, hello: "world".repeat(100) });
  const send = (encoding: string, data: Buffer) =>
    largeBody(new Request("http://x/", { method: "PUT", headers: encoding ? { "content-encoding": encoding } : {}, body: new Uint8Array(data) }));
  for (const [enc, data] of [["gzip", gzipSync(json)], ["deflate", deflateSync(json)], ["deflate", deflateRawSync(json)], ["", Buffer.from(json)]] as const) {
    const r = await send(enc, data);
    assert.ok(!(r instanceof Response), enc);
    assert.equal((r as { hello: string }).hello.length, 500);
  }
  const junk = await send("gzip", Buffer.from("nope"));
  assert.ok(junk instanceof Response && junk.status === 400);
  const array = await send("", Buffer.from("[1,2]"));
  assert.ok(array instanceof Response && array.status === 400);
});
