defmodule ChatAppWeb.Router do
  use ChatAppWeb, :router

  import ChatAppWeb.UserSession

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {ChatAppWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
    plug :fetch_current_user
  end

  scope "/", ChatAppWeb do
    pipe_through :browser

    post "/join", SessionController, :create
    delete "/leave", SessionController, :delete

    live_session :current_user, on_mount: {ChatAppWeb.UserSession, :mount_current_user} do
      live "/", LobbyLive
    end

    # Predates rooms; kept so old links and screenshots still land somewhere
    get "/chat", RoomController, :default

    live_session :joined, on_mount: {ChatAppWeb.UserSession, :require_joined} do
      live "/rooms", RoomsLive
      live "/rooms/:id", ChatLive
    end
  end

  # Enable LiveDashboard in development
  if Application.compile_env(:chat_app, :dev_routes) do
    # If you want to use the LiveDashboard in production, you should put
    # it behind authentication and allow only admins to access it.
    # If your application does not have an admins-only section yet,
    # you can use Plug.BasicAuth to set up some basic authentication
    # as long as you are also using SSL (which you should anyway).
    import Phoenix.LiveDashboard.Router

    scope "/dev" do
      pipe_through :browser

      live_dashboard "/dashboard", metrics: ChatAppWeb.Telemetry
    end
  end
end
