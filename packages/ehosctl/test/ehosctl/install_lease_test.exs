defmodule Ehosctl.InstallLeaseTest do
  use Ehosctl.Case, async: true

  import ExUnit.CaptureIO

  alias Ehosctl.ClockMock
  alias Ehosctl.ClusterLeaseMock
  alias Ehosctl.InstallLease

  @moduletag :tmp_dir

  @now ~U[2026-12-17 10:00:00.000000Z]
  @done {:ok, %{text: "done", json: nil}}

  setup %{tmp_dir: dir} do
    # The monotonic clock a test moves, read by the run and its renewer alike.
    monotonic = :atomics.new(1, signed: true)
    stub(ClockMock, :now, fn -> @now end)
    stub(ClockMock, :monotonic, fn -> :atomics.get(monotonic, 1) end)
    stub(Ehosctl.OSMock, :hostname, fn -> "laptop" end)
    stub_env(%{"USER" => "emil"})
    %{opts: [home: Path.join(dir, "ehos")], monotonic: monotonic}
  end

  describe "held/3" do
    test "makes the Lease when there is none, runs the work while it is held, and frees it",
         %{opts: opts} do
      test = self()

      expect(ClusterLeaseMock, :read, fn platform ->
        send(test, {:read, platform})
        {:ok, nil}
      end)

      expect(ClusterLeaseMock, :create, fn _platform, spec ->
        send(test, {:created, spec})
        {:ok, "7"}
      end)

      expect(ClusterLeaseMock, :replace, fn _platform, spec, version ->
        send(test, {:freed, spec, version})
        {:ok, "8"}
      end)

      assert InstallLease.held("acme", opts, fn lease ->
               assert InstallLease.check(lease) == :ok
               @done
             end) == @done

      assert_received {:read, platform}
      assert platform == Ehosctl.Install.platform_options("acme", opts)
      assert_received {:created, %{holder: holder, renewed: @now, duration: 120}}
      assert holder =~ ~r/\A[0-9a-f]{12} emil@laptop\z/
      assert_received {:freed, %{holder: nil, renewed: @now, duration: 120}, "7"}
    end

    # A stop of ehosctl frees the Lease through its renewer, which the answer must not suspend.
    test "tells the answer to a stop that its renewer keeps the Lease, until it is freed",
         %{opts: opts} do
      test = self()
      held = make_ref()
      expect(ClusterLeaseMock, :read, fn _platform -> {:ok, nil} end)
      expect(ClusterLeaseMock, :create, fn _platform, _spec -> {:ok, "7"} end)

      expect(ClusterLeaseMock, :replace, fn _platform, _spec, "7" ->
        send(test, :freed)
        {:ok, "8"}
      end)

      expect(Ehosctl.StoppingMock, :holding, fn keeper, _free ->
        send(test, {:holding, keeper})
        held
      end)

      expect(Ehosctl.StoppingMock, :released, fn ^held ->
        send(test, :released)
        :ok
      end)

      InstallLease.held("acme", opts, fn lease ->
        send(test, {:renewer, lease.renewer})
        @done
      end)

      assert_received {:holding, keeper}
      assert_received {:renewer, ^keeper}
      assert {:messages, [:freed, :released]} = Process.info(self(), :messages)
    end

    test "takes a Lease that is free or expired at its version", %{opts: opts} do
      test = self()

      for lease <- [
            %{holder: nil, renewed: nil, duration: nil, version: "3"},
            %{
              holder: "abc other@desk",
              renewed: DateTime.add(@now, -121),
              duration: 120,
              version: "3"
            }
          ] do
        expect(ClusterLeaseMock, :read, fn _platform -> {:ok, lease} end)

        expect(ClusterLeaseMock, :replace, 2, fn _platform, spec, version ->
          send(test, {:replaced, spec.holder != nil, version})
          {:ok, "4"}
        end)

        assert InstallLease.held("acme", opts, fn _lease -> @done end) == @done
        assert_received {:replaced, true, "3"}
        assert_received {:replaced, false, "4"}
      end
    end

    test "is refused while another run holds the Lease, with nothing run or written",
         %{opts: opts} do
      kubectl =
        "kubectl --kubeconfig #{EhosPlatform.Shell.word(Path.join(opts[:home], "acme/kubeconfig"))} " <>
          "--context ehos-acme"

      for {renewed, refusal} <- [
            {DateTime.add(@now, -30),
             "Another ehosctl command runs on acme: abc other@desk holds the installation's Lease " <>
               "until 17 December 2026, 10:01 UTC, unless it renews it. ehosctl changed nothing. " <>
               "Run the command again once that command ended."},
            {DateTime.add(@now, 600),
             Ehosctl.Failure.new("ehosctl changed nothing.",
               reason:
                 "abc other@desk renewed the Lease of acme at 17 December 2026, 10:10 UTC, " <>
                   "later than the clock of this computer.",
               advice:
                 "Set the clocks of both computers to the right time, then run the command " <>
                   "again. If the command on that computer ended without freeing the Lease, " <>
                   "delete the Lease first. Kubernetes refuses this delete once that command " <>
                   "renewed the Lease again:",
               to_do: [
                 ~s[printf '%s' '{"apiVersion":"v1","kind":"DeleteOptions",] <>
                   ~s["preconditions":{"resourceVersion":"3"}}' | #{kubectl} delete --raw ] <>
                   "/apis/coordination.k8s.io/v1/namespaces/ehos-system/leases/ehosctl-install -f -"
               ]
             )}
          ] do
        expect(ClusterLeaseMock, :read, fn _platform ->
          {:ok, %{holder: "abc other@desk", renewed: renewed, duration: 120, version: "3"}}
        end)

        assert InstallLease.held("acme", opts, fn _lease -> flunk("ran") end) ==
                 {:error, :refused, refusal}
      end
    end

    test "settles a write refused or unanswered by reading what the Lease holds", %{opts: opts} do
      test = self()

      # Another run made it first; then a write that went through without an answer.
      for {answer, after_write, expected} <- [
            {:conflict,
             fn _holder ->
               %{holder: "abc other@desk", renewed: @now, duration: 120, version: "5"}
             end, :refused},
            {{:error, "kubectl timed out"},
             fn holder -> %{holder: holder, renewed: @now, duration: 120, version: "5"} end,
             :held},
            {{:error, EhosPlatform.Failure.exited("kubectl", 1, "Forbidden\n")},
             fn _holder -> nil end, :failed}
          ] do
        expect(ClusterLeaseMock, :read, fn _platform -> {:ok, nil} end)

        expect(ClusterLeaseMock, :create, fn _platform, spec ->
          send(test, {:holder, spec.holder})
          answer
        end)

        expect(ClusterLeaseMock, :read, fn _platform ->
          assert_received {:holder, holder}
          {:ok, after_write.(holder)}
        end)

        if expected == :held,
          do: expect(ClusterLeaseMock, :replace, fn _platform, _spec, "5" -> {:ok, "6"} end)

        result = InstallLease.held("acme", opts, fn _lease -> @done end)

        case expected do
          :held ->
            assert result == @done

          :refused ->
            assert {:error, :refused, "Another ehosctl command runs on acme: " <> _} = result

          :failed ->
            assert result ==
                     {:error, :failed,
                      Ehosctl.PlatformReport.failure(
                        EhosPlatform.Failure.exited("kubectl", 1, "Forbidden\n")
                      )}

            # What a person sees, printed whole.
            assert {:error, :failed, message} = result
            said = capture_io(:stderr, fn -> Ehosctl.Output.error(:failed, message, false) end)
            assert said =~ "Forbidden"
        end
      end
    end

    test "frees the Lease after work that failed or raised", %{opts: opts} do
      test = self()

      stub(ClusterLeaseMock, :replace, fn _platform, spec, version ->
        send(test, {:freed, spec.holder, version})
        {:ok, "2"}
      end)

      failed = {:error, :failed, "Helm failed."}
      assert InstallLease.held("acme", opts, fn _lease -> failed end) == failed
      assert_received {:freed, nil, "1"}

      assert_raise RuntimeError, fn ->
        InstallLease.held("acme", opts, fn _lease -> raise "boom" end)
      end

      assert_received {:freed, nil, "1"}
    end

    test "says a free that failed beside the outcome, which it leaves", %{opts: opts} do
      stub(ClusterLeaseMock, :replace, fn _platform, _spec, _version -> {:error, "no answer"} end)

      said =
        capture_io(:stderr, fn ->
          assert InstallLease.held("acme", opts, fn _lease -> @done end) == @done
        end)

      assert said =~ "ehosctl could not free the Lease of acme."
      assert said =~ "Another ehosctl command on acme is refused until it expires, in 2 minutes."
    end

    # A renewal that went through with no answer leaves ehosctl a version behind its own Lease.
    test "frees its own Lease at the version read when the free meets a change", %{opts: opts} do
      test = self()

      stub(ClusterLeaseMock, :replace, fn
        _platform, %{holder: nil}, "1" ->
          :conflict

        _platform, %{holder: nil}, version ->
          send(test, {:freed, version})
          {:ok, "8"}
      end)

      InstallLease.held("acme", opts, fn lease ->
        stub(ClusterLeaseMock, :read, fn _platform ->
          {:ok, %{holder: lease.holder, renewed: @now, duration: 120, version: "7"}}
        end)

        @done
      end)

      assert_received {:freed, "7"}
    end

    test "says a Lease another run took as lost, not as one that blocks", %{opts: opts} do
      stub(ClusterLeaseMock, :replace, fn _platform, _spec, _version -> :conflict end)

      said =
        capture_io(:stderr, fn ->
          assert InstallLease.held("acme", opts, fn _lease ->
                   stub(ClusterLeaseMock, :read, fn _platform ->
                     {:ok,
                      %{holder: "f00d other@host", renewed: @now, duration: 120, version: "9"}}
                   end)

                   @done
                 end) == @done
        end)

      assert said =~ "ehosctl lost the Lease of acme before this command ended."
      refute said =~ "refused until it expires"
    end
  end

  describe "renewal" do
    test "renews at the version it holds, and frees at the version of the last renewal",
         %{opts: opts} do
      test = self()

      stub(ClusterLeaseMock, :replace, fn _platform, spec, version ->
        send(test, {:replaced, spec.holder != nil, version})
        {:ok, Integer.to_string(String.to_integer(version) + 1)}
      end)

      InstallLease.held("acme", Keyword.put(opts, :renew_every, 1), fn _lease ->
        assert_receive {:replaced, true, "1"}
        assert_receive {:replaced, true, "2"}
        @done
      end)

      # The free comes after the renewal under way, at the version it gave.
      assert_receive {:replaced, false, freed_at}
      renewals = for {:replaced, true, version} <- flush(), do: version
      assert freed_at == Integer.to_string(3 + length(renewals))
    end

    test "check/1 answers no once the last renewal that passed is 90 seconds old",
         %{opts: opts, monotonic: monotonic} do
      InstallLease.held("acme", opts, fn lease ->
        :atomics.put(monotonic, 1, 89_999)
        assert InstallLease.check(lease) == :ok
        :atomics.put(monotonic, 1, 90_000)

        assert InstallLease.check(lease) ==
                 {:error,
                  "This run lost the installation's Lease: it could not renew it in time, and " <>
                    "another ehosctl command may run now."}

        @done
      end)
    end

    # The monotonic clock stops while the computer sleeps, and the time of day does not.
    test "check/1 answers no after a sleep of 90 seconds or more",
         %{opts: opts} do
      InstallLease.held("acme", opts, fn lease ->
        stub(ClockMock, :now, fn -> DateTime.add(@now, 89_999, :millisecond) end)
        assert InstallLease.check(lease) == :ok

        for slept <- [90, 120] do
          stub(ClockMock, :now, fn -> DateTime.add(@now, slept) end)

          assert {:error, "This run lost the installation's Lease" <> _} =
                   InstallLease.check(lease)
        end

        @done
      end)
    end

    test "a renewal that passes after a sleep moves the deadline", %{opts: opts} do
      test = self()

      stub(ClusterLeaseMock, :replace, fn _platform, spec, _version ->
        send(test, {:renewing, spec.renewed})
        {:ok, "2"}
      end)

      InstallLease.held("acme", Keyword.put(opts, :renew_every, 1), fn lease ->
        awake = DateTime.add(@now, 120)
        stub(ClockMock, :now, fn -> awake end)
        # A renewal reads the clock before it makes the Lease's record, so the first one here can
        # count from before the sleep. The third starts once the second moved the deadline.
        assert_receive {:renewing, ^awake}
        assert_receive {:renewing, ^awake}
        assert_receive {:renewing, ^awake}
        assert InstallLease.check(lease) == :ok
        @done
      end)
    end

    test "check/1 counts on the monotonic clock when the time of day is set back",
         %{opts: opts, monotonic: monotonic} do
      InstallLease.held("acme", opts, fn lease ->
        stub(ClockMock, :now, fn -> DateTime.add(@now, -3600) end)
        assert InstallLease.check(lease) == :ok
        :atomics.put(monotonic, 1, 90_000)
        assert {:error, "This run lost the installation's Lease" <> _} = InstallLease.check(lease)
        @done
      end)
    end

    test "confirm/1 answers no for a Lease of this run that expired", %{opts: opts} do
      Ehosctl.FakeLease.stub()

      InstallLease.held("acme", opts, fn lease ->
        # Awake again after a sleep, before the next renewal: any run can take the Lease now.
        stub(ClockMock, :now, fn -> DateTime.add(@now, 120) end)
        assert InstallLease.confirm(lease) == :ok
        stub(ClockMock, :now, fn -> DateTime.add(@now, 121) end)

        assert {:error, :failed, "This run lost the installation's Lease" <> _} =
                 InstallLease.confirm(lease)

        @done
      end)
    end

    test "confirm/1 asks the cluster who holds the Lease", %{opts: opts} do
      agent = Ehosctl.FakeLease.stub()

      InstallLease.held("acme", opts, fn lease ->
        assert InstallLease.confirm(lease) == :ok

        Ehosctl.FakeLease.taken(agent, "abc other@desk")
        # Its last renewal is recent, so its own clocks do not know it yet.
        assert InstallLease.check(lease) == :ok

        assert {:error, :failed, "This run lost the installation's Lease" <> _} =
                 InstallLease.confirm(lease)

        stub(Ehosctl.ClusterLeaseMock, :read, fn _platform -> {:error, "no answer"} end)
        assert {:error, :failed, _message} = InstallLease.confirm(lease)
        {:ok, ""}
      end)
    end

    # A read after a renewal with no answer shows this run as holder whether the write went
    # through or not: only the renewal time it wrote moves the deadline.
    test "a renewal with no answer moves the deadline only once the Lease shows it",
         %{opts: opts, monotonic: monotonic} do
      test = self()

      stub(ClusterLeaseMock, :replace, fn _platform, _spec, _version ->
        {:error, "no answer"}
      end)

      InstallLease.held("acme", Keyword.put(opts, :renew_every, 1), fn lease ->
        # The Lease still shows the take's record, and each renewal writes a later time.
        stub(ClusterLeaseMock, :read, fn _platform ->
          send(test, :reread)
          {:ok, %{holder: lease.holder, renewed: @now, duration: 120, version: "1"}}
        end)

        stub(ClockMock, :now, fn -> DateTime.add(@now, 30) end)

        flush()
        assert_receive :reread
        :atomics.put(monotonic, 1, 90_000)
        assert_receive :reread
        assert_receive :reread
        assert {:error, "This run lost the installation's Lease" <> _} = InstallLease.check(lease)
        @done
      end)
    end

    test "a renewal with no answer that the Lease shows moves the deadline",
         %{opts: opts, monotonic: monotonic} do
      test = self()
      renewed = DateTime.add(@now, 30)

      stub(ClusterLeaseMock, :replace, fn _platform, spec, _version ->
        send(test, {:renewing, spec.renewed})
        {:error, "no answer"}
      end)

      InstallLease.held("acme", Keyword.put(opts, :renew_every, 1), fn lease ->
        # Each renewal writes a later time than the take, and the Lease shows the one it wrote,
        # at a version of its own.
        stub(ClockMock, :now, fn -> renewed end)

        stub(ClusterLeaseMock, :read, fn _platform ->
          send(test, :reread)
          {:ok, %{holder: lease.holder, renewed: renewed, duration: 120, version: "2"}}
        end)

        assert_receive {:renewing, ^renewed}

        :atomics.put(monotonic, 1, 60_000)
        # The second read after this one belongs to a renewal that started at 60 seconds, and the
        # third is sent once that renewal moved the deadline.
        flush()
        assert_receive :reread
        assert_receive :reread
        assert_receive :reread
        :atomics.put(monotonic, 1, 120_000)
        assert InstallLease.check(lease) == :ok
        @done
      end)
    end

    # A renewal with no answer and no read, then a conflict whose read shows the Lease still
    # this run's at an earlier renewal: a write at the version read renews it at once, well
    # before the next renewal is due.
    test "a renewal that meets this run's own Lease renews it again at once",
         %{opts: opts, monotonic: monotonic} do
      test = self()
      calls = :counters.new(2, [])
      conflict_at = :atomics.new(1, signed: true)

      capture_io(:stderr, fn ->
        InstallLease.held("acme", Keyword.put(opts, :renew_every, 2_000), fn lease ->
          stub(ClockMock, :now, fn -> DateTime.add(@now, 30) end)

          stub(ClusterLeaseMock, :replace, fn _platform, _spec, version ->
            :counters.add(calls, 1, 1)

            case :counters.get(calls, 1) do
              1 ->
                {:error, "no answer"}

              2 ->
                :atomics.put(monotonic, 1, 60_000)
                :atomics.put(conflict_at, 1, System.monotonic_time(:millisecond))
                :conflict

              3 ->
                after_conflict =
                  System.monotonic_time(:millisecond) - :atomics.get(conflict_at, 1)

                send(test, {:retried, version, after_conflict})
                {:ok, "7"}

              _later ->
                :conflict
            end
          end)

          stub(ClusterLeaseMock, :read, fn _platform ->
            :counters.add(calls, 2, 1)

            if :counters.get(calls, 2) == 2,
              do: {:ok, %{holder: lease.holder, renewed: @now, duration: 120, version: "6"}},
              else: {:error, "no answer"}
          end)

          assert_receive {:retried, "6", after_conflict}, 6_000
          # The next renewal would write 2 seconds after the conflict.
          assert after_conflict < 1_000
          # The renewer records the renewal once the write answered, after the message.
          renewed_at(lease, 60_000)
          :atomics.put(monotonic, 1, 120_000)
          assert InstallLease.check(lease) == :ok
          @done
        end)
      end)
    end

    test "a renewal another run took loses the Lease, and check/1 says so", %{opts: opts} do
      test = self()

      stub(ClusterLeaseMock, :replace, fn _platform, _spec, _version ->
        send(test, :renewing)
        :conflict
      end)

      expect(ClusterLeaseMock, :read, fn _platform -> {:ok, nil} end)

      # The renewer's read, then the free's, after the renewer ended.
      expect(ClusterLeaseMock, :read, 2, fn _platform ->
        {:ok, %{holder: "abc other@desk", renewed: @now, duration: 120, version: "9"}}
      end)

      InstallLease.held("acme", Keyword.put(opts, :renew_every, 1), fn lease ->
        assert_receive :renewing
        # The renewer may end before the monitor: `:noproc` then.
        ref = Process.monitor(lease.renewer)
        assert_receive {:DOWN, ^ref, :process, _renewer, reason} when reason in [:normal, :noproc]
        assert {:error, "This run lost the installation's Lease" <> _} = InstallLease.check(lease)
        @done
      end)

      # A lost Lease is not freed: it is another run's now.
      refute_received :renewing
    end

    # A renewer that failed leaves the Lease naming this run: the free reads it, and frees it.
    test "frees the Lease at the version read when the renewer failed while the Lease is still this run's",
         %{opts: opts} do
      test = self()

      stub(ClusterLeaseMock, :replace, fn _platform, spec, version ->
        send(test, {:replaced, spec.holder, version})
        {:ok, "5"}
      end)

      InstallLease.held("acme", opts, fn lease ->
        stub(ClusterLeaseMock, :read, fn _platform ->
          {:ok, %{holder: lease.holder, renewed: @now, duration: 120, version: "4"}}
        end)

        ref = Process.monitor(lease.renewer)
        Process.exit(lease.renewer, :kill)
        assert_receive {:DOWN, ^ref, :process, _renewer, :killed}
        @done
      end)

      assert_received {:replaced, nil, "4"}
    end
  end

  defp renewed_at(lease, at, tries \\ 100) do
    cond do
      :atomics.get(lease.renewed, 1) == at ->
        :ok

      tries == 0 ->
        flunk("the renewal was not recorded")

      true ->
        Process.sleep(5)
        renewed_at(lease, at, tries - 1)
    end
  end

  defp flush do
    receive do
      message -> [message | flush()]
    after
      0 -> []
    end
  end
end
