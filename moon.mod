name = "moonbitstack/moonkart"

version = "0.4.0"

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
  "otter",
  "ristretto",
  "bigcache",
]

description = "A cache for MoonBit: bounded by count or weight, with expiry, loaders and eviction listeners."

import {
  "moonbitstack/moonast@0.5.0",
  "moonbitlang/parser@0.4.9",
  "moonbitlang/async@0.22.11",
  "moonbitstack/moonbase@0.7.0",
  "moonbitstack/moonknob@0.4.0",
  "moonbitstack/moonstl@0.7.1",
  "moonbitstack/moonsync@0.3.1",
  "moonbitstack/moonvar@0.4.0",
}

source = "src"

preferred_target = "native"
