# The proxy `EhosBus.SuiteTest` runs `EhosContract.Bus.Suite` through, started before the test
# modules are loaded, since the suite takes its adapter's options when its module is.
EhosBus.TestProxy.start_named(EhosBus.SuiteProxy)

ExUnit.start(capture_log: true)
