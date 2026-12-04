# pgBackRest info --repo=N --output=json; never mix backup timestamps across repos.
[.[] | select(.name == "ion")] as $stanzas
| [$stanzas[] | .repo[]? | select(.key == $repo)] as $repos
| ([$stanzas[] | .backup[]? | select(.database["repo-key"] == $repo and .error == false) | .timestamp.stop] | max) as $last
| (if $last == null then null else ($now - $last | floor) end) as $age
| {
    repo: $repo,
    ok: (($stanzas | length) == 1
      and all($stanzas[]; .status.code == 0)
      and ($repos | length) == 1
      and all($repos[]; .status.code == 0)
      and $age != null and $age >= 0 and $age <= 93600),
    backup_age_seconds: $age
  }
