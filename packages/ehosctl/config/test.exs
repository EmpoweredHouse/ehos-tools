import Config

config :ehosctl, Ehosctl.ServerAdministrators, impl: Ehosctl.ServerAdministratorsMock
config :ehosctl, Ehosctl.RecoveryCheck, impl: Ehosctl.RecoveryCheckMock
config :ehosctl, Ehosctl.ServerState, impl: Ehosctl.ServerStateMock
config :ehosctl, Ehosctl.StatePassphrase, impl: Ehosctl.StatePassphraseMock
config :ehosctl, Ehosctl.SystemEnv, impl: Ehosctl.SystemEnvMock
config :ehosctl, Ehosctl.OS, impl: Ehosctl.OSMock
config :ehosctl, Ehosctl.GitHubApp, impl: Ehosctl.GitHubAppMock
config :ehosctl, Ehosctl.Here, impl: Ehosctl.HereMock
config :ehosctl, Ehosctl.Runner, impl: Ehosctl.RunnerMock
config :ehosctl, Ehosctl.Browser, impl: Ehosctl.BrowserMock
config :ehosctl, Ehosctl.ClusterLease, impl: Ehosctl.ClusterLeaseMock
config :ehosctl, Ehosctl.Clock, impl: Ehosctl.ClockMock
config :ehosctl, Ehosctl.FileSystem, impl: Ehosctl.FileSystemMock
config :ehosctl, Ehosctl.Terminal, impl: Ehosctl.TerminalMock
config :ehosctl, Ehosctl.HTTP, impl: Ehosctl.HTTPMock
config :ehosctl, Ehosctl.SignIn, impl: Ehosctl.SignInMock
config :ehosctl, Ehosctl.SystemKeychain, impl: Ehosctl.SystemKeychainMock
config :ehosctl, Ehosctl.Tunnel, impl: Ehosctl.TunnelMock
config :ehosctl, Ehosctl.Stop, impl: Ehosctl.StopMock
config :ehosctl, Ehosctl.Stopping, impl: Ehosctl.StoppingMock
