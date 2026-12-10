# The cases' test runs real git in this repository, as `packages/review`'s tests do in theirs:
# no global or system configuration, so a developer's hooks, signing or fsmonitor never run, and
# none of the variables git names as a repository's own, which a git hook running `mix check`
# inherits and which would point `git -C` at another repository (ehos-tools#591).
System.put_env(%{"GIT_CONFIG_GLOBAL" => "/dev/null", "GIT_CONFIG_NOSYSTEM" => "1"})
{local_vars, 0} = System.cmd("git", ["rev-parse", "--local-env-vars"])
Enum.each(["GIT_TEMPLATE_DIR" | String.split(local_vars)], &System.delete_env/1)

Hammox.defmock(Bench.GitMock, for: Bench.Git)
Hammox.defmock(Bench.ClaudeMock, for: Bench.Claude)
Hammox.defmock(Bench.ClockMock, for: Bench.Clock)

ExUnit.start()
