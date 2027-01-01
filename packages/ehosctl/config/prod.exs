import Config

config :ehosctl, Ehosctl.ServerAdministrators, impl: Ehosctl.ServerAdministratorsImpl
config :ehosctl, Ehosctl.RecoveryCheck, impl: Ehosctl.RecoveryCheckImpl
config :ehosctl, Ehosctl.ServerState, impl: Ehosctl.ServerStateImpl
config :ehosctl, Ehosctl.StatePassphrase, impl: Ehosctl.StatePassphraseImpl
config :ehosctl, Ehosctl.SystemEnv, impl: Ehosctl.SystemEnvImpl
config :ehosctl, Ehosctl.OS, impl: Ehosctl.OSImpl
config :ehosctl, Ehosctl.GitHubApp, impl: Ehosctl.GitHubAppImpl
config :ehosctl, Ehosctl.Here, impl: Ehosctl.HereImpl
config :ehosctl, Ehosctl.Runner, impl: Ehosctl.RunnerImpl
config :ehosctl, Ehosctl.Browser, impl: Ehosctl.BrowserImpl
config :ehosctl, Ehosctl.ClusterLease, impl: Ehosctl.ClusterLeaseImpl
config :ehosctl, Ehosctl.Clock, impl: Ehosctl.ClockImpl
config :ehosctl, Ehosctl.FileSystem, impl: Ehosctl.FileSystemImpl
config :ehosctl, Ehosctl.Terminal, impl: Ehosctl.TerminalImpl
config :ehosctl, Ehosctl.HTTP, impl: Ehosctl.HTTPImpl
config :ehosctl, Ehosctl.SignIn, impl: Ehosctl.SignInImpl
config :ehosctl, Ehosctl.SystemKeychain, impl: Ehosctl.SystemKeychainImpl
config :ehosctl, Ehosctl.Tunnel, impl: EhosTunnel.ClientImpl
config :ehosctl, Ehosctl.Stop, impl: Ehosctl.StopImpl
config :ehosctl, Ehosctl.Stopping, impl: Ehosctl.StoppingImpl
