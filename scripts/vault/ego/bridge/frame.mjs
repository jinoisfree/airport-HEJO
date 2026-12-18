// One bounded frame per pipe. EOF is required before acting on a message.
const limit = 1024;

export function frame(value) {
  // Match Swift's sortedKeys for the fixture's ASCII object keys.
  const body = Buffer.from(JSON.stringify(value, (_, item) =>
    item && typeof item === "object" && !Array.isArray(item)
      ? Object.fromEntries(Object.keys(item).sort().map(key => [key, item[key]]))
      : item));
  if (body.length > limit) throw new Error("fixture too large");
  const header = Buffer.alloc(4);
  header.writeUInt32LE(body.length);
  return Buffer.concat([header, body]);
}

export async function readFrame(pipe) {
  let bytes = Buffer.alloc(0);
  for await (const chunk of pipe) {
    if (bytes.length + chunk.length > limit + 4) throw new Error("fixture too large");
    bytes = Buffer.concat([bytes, chunk]);
    if (bytes.length >= 4 && bytes.readUInt32LE() > limit) throw new Error("invalid size");
  }
  if (bytes.length < 4 || bytes.readUInt32LE() !== bytes.length - 4) {
    throw new Error("incomplete or duplicate fixture");
  }
  const value = JSON.parse(bytes.subarray(4).toString());
  if (!bytes.equals(frame(value))) throw new Error("invalid fixture encoding");
  return value;
}
