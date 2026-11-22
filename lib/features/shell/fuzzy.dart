// The command palette's matcher, kept small and on its own so it can be tested
// without a widget tree.
//
// Subsequence matching, the same idea every palette uses: the query's characters
// have to appear in the target in order, not necessarily next to each other.
// Adjacent runs and characters that start a word score higher, so `settings`
// ranks "Settings" above a target that merely happens to contain s…g in order.

/// The score of matching [query] against [haystack], or null when [query] is not
/// a subsequence of it. An empty query matches everything with a score of 0.
int? fuzzyScore(String query, String haystack) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return 0;
  final h = haystack.toLowerCase();
  var qi = 0;
  var score = 0;
  var previous = -1;
  for (var hi = 0; hi < h.length && qi < q.length; hi++) {
    if (h[hi] != q[qi]) continue;
    score += 1;
    // An adjacent run reads as a real substring rather than scattered letters.
    if (hi == previous + 1) score += 2;
    // A word start (index 0, or just after a separator) is the strongest hint.
    if (hi == 0 || !_isWordChar(h[hi - 1])) score += 3;
    previous = hi;
    qi++;
  }
  return qi == q.length ? score : null;
}

/// The best score across several spellings of the same thing (the localized
/// label and the English one), or null when none match.
int? bestFuzzyScore(String query, Iterable<String> haystacks) {
  int? best;
  for (final haystack in haystacks) {
    final score = fuzzyScore(query, haystack);
    if (score != null && (best == null || score > best)) best = score;
  }
  return best;
}

bool _isWordChar(String c) {
  final code = c.codeUnitAt(0);
  final isDigit = code >= 0x30 && code <= 0x39;
  final isLower = code >= 0x61 && code <= 0x7A;
  final isUpper = code >= 0x41 && code <= 0x5A;
  return isDigit || isLower || isUpper;
}
