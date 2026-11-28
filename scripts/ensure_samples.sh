# Sourced by the test scripts: (re)generates the synthetic samples in Tests/samples when missing.
_SAMPLES=Tests/samples   # own name, so it never overwrites the caller's $S
[[ -f $_SAMPLES/photo.jpg && -f $_SAMPLES/clip.mov ]] || swift scripts/make_samples.swift $_SAMPLES >/dev/null 2>&1
[[ -f $_SAMPLES/speech.aiff ]] || say -o $_SAMPLES/speech.aiff "This is a FileOps audio sample for testing conversions."
[[ -f $_SAMPLES/report.pdf ]] || swift scripts/make_pdf_sample.swift $_SAMPLES >/dev/null 2>&1
[[ -f $_SAMPLES/deck.pptx ]] || python3 scripts/make_pptx_sample.py $_SAMPLES >/dev/null

# finish <paths…>: prints the summary and sets the exit status. When everything passed, deletes this
# run's outputs (paths given) so test runs don't pile up; when something failed, keeps them to inspect.
# The compile cache (.build) goes either way, unless FILEOPS_KEEP_BUILD=1 (scripts/test_all.sh and
# check_updates.sh set it while they run several steps, and delete it once at the end).
finish() {
  echo "--- $pass passed, $fail failed"
  [[ -n ${FILEOPS_KEEP_BUILD:-} ]] || rm -rf -- .build
  if (( fail == 0 )); then
    rm -rf -- "$@"; rmdir Tests/out 2>/dev/null
  else
    print -r -- "outputs kept for inspection: $*"
  fi
  (( fail == 0 ))
}
