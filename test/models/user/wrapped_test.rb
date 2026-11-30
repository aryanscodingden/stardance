require "test_helper"

class User::WrappedTest < ActiveSupport::TestCase
  setup do
    @user = create_user(slack_id: "U_WRAPPED", display_name: "wrapped_builder")
    @wrapped = User::Wrapped.new(@user)
  end

  test "sums earnings by category and spending" do
    attendance = ShowAndTellAttendance.create!(user: @user, date: Date.current)
    @user.ledger_entries.create!(amount: 400, reason: "Grant", ledgerable: @user)
    @user.ledger_entries.create!(amount: 75, reason: "Show and tell", ledgerable: attendance)
    @user.ledger_entries.create!(amount: -60, reason: "Adjustment", ledgerable: @user)

    assert_equal({ "Manual grants & adjustments" => 400, "Show & tell payouts" => 75 }, @wrapped.earnings)
    assert_equal 475, @wrapped.total_earned
    assert_equal 60, @wrapped.total_spent
  end

  test "credits ship payouts and virality to shipped projects" do
    project = create_project("Nebula", shipped_at: Time.current, marked_fire_at: Time.current)
    ship_event = Post::ShipEvent.create!(body: "Shipped!", uploading_attachments: true)
    project.posts.create!(user: @user, postable: ship_event)
    @user.ledger_entries.create!(amount: 300, reason: "Ship payout", ledgerable: ship_event)
    @user.ledger_entries.create!(amount: 50, reason: "Virality", ledgerable: project)
    create_project("Draft")

    assert_equal [ [ project, 350 ] ], @wrapped.shipped_projects
    assert_equal 1, @wrapped.super_stars
  end

  test "counts devlogs and finds the project with the most time" do
    first = create_project("First")
    second = create_project("Second")
    [ [ first, 1.hour ], [ first, 2.hours ], [ second, 4.hours ] ].each do |project, duration|
      project.posts.create!(user: @user, postable: Post::Devlog.create!(body: "Progress", duration_seconds: duration.to_i, uploading_attachments: true))
    end

    assert_equal 3, @wrapped.devlog_count
    assert_equal 7.0, @wrapped.devlog_hours
    assert_equal second, @wrapped.top_devlog_project
  end

  test "ranks the user on the leaderboard only when they opted in" do
    assert_nil @wrapped.leaderboard_rank

    other = create_user(slack_id: "U_LEADER", display_name: "leader")
    [ [ @user, 100 ], [ other, 300 ] ].each do |user, earned|
      user.update!(approx_total_earned: earned)
      (user.preference || user.build_preference).update!(leaderboard_optin: true)
    end

    assert_equal 2, @wrapped.leaderboard_rank
    assert_equal 2, @wrapped.leaderboard_size
  end

  private

  def create_project(title, **attributes)
    Project.create!(title: title, **attributes).tap do |project|
      Project::Membership.create!(project: project, user: @user, role: :owner)
    end
  end
end
