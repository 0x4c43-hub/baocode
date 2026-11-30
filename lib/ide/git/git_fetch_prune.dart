/// Extra flags for the custom build's Fetch (Prune) and Fetch (Delete).
/// Kept out of [IdeGitService.fetch] so an upstream change to that method
/// has a smaller surface to conflict with.
List<String> ideGitFetchPruneFlags({bool prune = false, bool pruneTags = false}) => [
  if (prune) '--prune',
  if (pruneTags) '--prune-tags',
];
