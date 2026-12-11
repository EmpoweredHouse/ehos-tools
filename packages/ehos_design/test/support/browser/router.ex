defmodule EhosDesign.Browser.Router do
  @moduledoc false
  # The browser test's routes: the form of the listbox, and the page of badges and a card's head.

  use Phoenix.Router
  import Phoenix.LiveView.Router

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :put_root_layout, html: {EhosDesign.Browser.Layout, :root}
    plug :protect_from_forgery
  end

  pipeline :typeset do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :put_root_layout, html: {EhosDesign.Browser.Layout, :text}
    plug :protect_from_forgery
  end

  scope "/" do
    pipe_through :browser
    live "/", EhosDesign.Browser.FormLive
  end

  scope "/" do
    pipe_through :typeset
    live "/text", EhosDesign.Browser.TextLive
  end
end
