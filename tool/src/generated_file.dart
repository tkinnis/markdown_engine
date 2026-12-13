/// Whether a committed generated file equals the one regenerated from the
/// pinned inputs; a generator's `--check` fails when it does not.
bool generatedFileMatches(String committed, String regenerated) =>
    committed == regenerated;
