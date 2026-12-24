/// Preview playback module (libmpv via media_kit).
///
/// Phase 2 (lossless cut) adds the shared preview player here:
/// scrub timeline, frame stepping, and verification playback
/// for the dedup/crop tools in phase 3. Until then this module
/// intentionally contains no UI — tools that need preview are
/// registered as not yet available.
library;
