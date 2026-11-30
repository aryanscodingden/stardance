require "test_helper"

class WrappedControllerTest < ActionDispatch::IntegrationTest
  setup do
    @user = create_user(slack_id: "U_WRAPPED_PAGE", display_name: "wrapped_page")
    sign_in(@user)
  end

  test "index shows only the signed-in user's recap" do
    @user.ledger_entries.create!(amount: 42, reason: "Grant", ledgerable: @user)
    other = create_user(slack_id: "U_WRAPPED_OTHER", display_name: "wrapped_other")
    other.ledger_entries.create!(amount: 99, reason: "Grant", ledgerable: other)

    get wrapped_path

    assert_response :success
    assert_select "h1", text: /Your Stardance/
    assert_select ".wrapped__stat-value", text: "+42"
    assert_select ".wrapped__stat-value", text: "+99", count: 0
    assert_select "a.sidebar__nav-link[href=?]", wrapped_path
  end

  test "index caches the recap for each user" do
    @user.ledger_entries.create!(amount: 42, reason: "Grant", ledgerable: @user)

    with_fragment_caching do
      get wrapped_path
      @user.ledger_entries.create!(amount: 8, reason: "Later grant", ledgerable: @user)
      get wrapped_path
    end

    assert_select ".wrapped__stat-value", text: "+42"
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
