require "test_helper"

class WrappedControllerTest < ActionDispatch::IntegrationTest
  setup do
    @user = create_user(slack_id: "U_WRAPPED_PAGE", display_name: "wrapped_page")
    sign_in(@user)
  end

  test "index renders only the signed-in user's recap as a deck" do
    @user.ledger_entries.create!(amount: 42, reason: "Grant", ledgerable: @user)
    other = create_user(slack_id: "U_WRAPPED_OTHER", display_name: "wrapped_other")
    other.ledger_entries.create!(amount: 99, reason: "Grant", ledgerable: other)

    get wrapped_path

    assert_response :success
    assert_select "a.sidebar__nav-link[href=?]", wrapped_path
    assert_select ".wrapped-page__slide", 13
    assert_select ".wrapped-page__slide:not([hidden])", 1
    assert_select ".wrapped-page__dot", 13
    assert_select ".wrapped-page__breakdown-amount", text: "+42"
    assert_select ".wrapped-page__breakdown-amount", text: "+99", count: 0
  end

  test "index renders the optional slides when there is something to show" do
    project = Project.create!(title: "Viral Ship", ship_status: "approved", shipped_at: Time.current, duration_seconds: 3600, marked_fire_at: Time.current)
    Project::Membership.create!(project: project, user: @user, role: :owner)
    ship_event = Post::ShipEvent.create!(body: "Ship", uploading_attachments: true, multiplier: 2.0)
    project.posts.create!(user: @user, postable: ship_event)
    project.posts.create!(user: @user, postable: Post::Devlog.create!(body: "Progress", duration_seconds: 3600, uploading_attachments: true))
    @user.ledger_entries.create!(amount: 100, reason: "Ship payout", ledgerable: ship_event)
    @user.ledger_entries.create!(amount: 50, reason: "Virality bonus", ledgerable: project)
    @user.update!(approx_total_earned: 150)
    (@user.preference || @user.build_preference).update!(leaderboard_optin: true)

    get wrapped_path

    assert_response :success
    %w[most-time leaderboard super-stars best-ship stardust-per-hour virality].each { |slide| assert_select "#wrapped-#{slide}" }
  end

  test "index caches the recap for each user" do
    @user.ledger_entries.create!(amount: 42, reason: "Grant", ledgerable: @user)

    with_fragment_caching do
      get wrapped_path
      @user.ledger_entries.create!(amount: 8, reason: "Later grant", ledgerable: @user)
      get wrapped_path
    end

    assert_select ".wrapped-page__breakdown-amount", text: "+42"
  end

  test "index requires a signed-in user" do
    reset!

    get wrapped_path

    assert_response :redirect
  end

  private

  def with_fragment_caching
    caching, store = ActionController::Base.perform_caching, ActionController::Base.cache_store
    ActionController::Base.perform_caching = true
    ActionController::Base.cache_store = ActiveSupport::Cache::MemoryStore.new
    yield
  ensure
    ActionController::Base.perform_caching = caching
    ActionController::Base.cache_store = store
  end
end
