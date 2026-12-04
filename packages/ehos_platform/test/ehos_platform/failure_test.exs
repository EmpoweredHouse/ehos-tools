defmodule EhosPlatform.FailureTest do
  use ExUnit.Case, async: true

  alias EhosPlatform.Failure

  doctest Failure

  test "takes a secret out of what failed and out of what each program printed" do
    failure =
      "`kubectl` failed with exit status 1."
      |> Failure.new("kubectl", "error: rejected s3cret")
      |> Failure.added(" The password s3cret was refused.")

    assert Failure.map_text(failure, &String.replace(&1, "s3cret", "[the password]")) ==
             %Failure{
               said:
                 "`kubectl` failed with exit status 1. The password [the password] was refused.",
               tool_output: [{"kubectl", "error: rejected [the password]"}]
             }

    assert Failure.map_text("It failed: s3cret", &String.replace(&1, "s3cret", "[x]")) ==
             "It failed: [x]"
  end

  test "keeps a sentence alone when the program printed nothing but white space" do
    assert Failure.printed("`ssh` could not open the tunnel.", "ssh", " \n") ==
             "`ssh` could not open the tunnel."

    assert Failure.printed("`ssh` could not open the tunnel.", "ssh", "bind: in use\n") ==
             Failure.new("`ssh` could not open the tunnel.", "ssh", "bind: in use\n")
  end

  test "puts a sentence around a string, and around what failed with the output apart" do
    assert Failure.within("`helm` failed.", "It stopped: ", " Run it again.") ==
             "It stopped: `helm` failed. Run it again."
  end

  test "keeps that an apply had started through what is added, put around and joined" do
    applied = Failure.applied("`tofu apply` failed.")

    assert Failure.added(applied, " Run it again.") ==
             %Failure{said: "`tofu apply` failed. Run it again.", applied: true}

    assert Failure.within(applied, "It stopped: ", ".") ==
             %Failure{said: "It stopped: `tofu apply` failed..", applied: true}

    assert Failure.map_text(applied, &String.upcase/1) ==
             %Failure{said: "`TOFU APPLY` FAILED.", applied: true}

    assert Failure.joined("It stopped.", " Also: ", applied) ==
             %Failure{said: "It stopped. Also: `tofu apply` failed.", applied: true}

    assert Failure.joined(Failure.new("It failed.", "tofu", "Error"), " Also: ", applied) ==
             %Failure{
               said: "It failed. Also: `tofu apply` failed.",
               tool_output: [{"tofu", "Error"}],
               applied: true
             }

    assert Failure.joined("It stopped.", " Also: ", "it failed.") ==
             "It stopped. Also: it failed."
  end
end
