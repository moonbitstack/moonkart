name = "moonbitstack/moonkart"

version = "0.2.8"

readme = "README.md"

repository = "https://github.com/moonbitstack/moonkart"

license = "Apache-2.0"

keywords = [
  "cache",
  "caching",
  "lru",
  "tinylfu",
  "w-tinylfu",
  "s3fifo",
  "arc",
  "s3-fifo",
  "trace",
  "benchmark",
  "hit-rate",
  "eviction-policy",
  "ttl",
  "tti",
  "expiry",
  "eviction",
  "loader",
  "concurrent",
  "disk-cache",
  "two-tier",
  "refresh",
  "stale-while-revalidate",
  "localstorage",
  "web-storage",
  "admission",
  "caffeine",
  "moka",
  "moonbit",
]

description = "A cache for MoonBit: bounded by count or weight, with expiry, loaders and eviction listeners."

import {
  "moonbitstack/moonast@0.3.3",
  "moonbitlang/parser@0.4.9",
  "moonbitlang/async@0.22.11",
  "moonbitstack/moonbase@0.6.0",
  "moonbitstack/moonknob@0.3.1",
  "moonbitstack/moonstl@0.6.1",
  "moonbitstack/moonsync@0.2.1",
  "moonbitstack/moonvar@0.3.5",
}

source = "src"

preferred_target = "native"
