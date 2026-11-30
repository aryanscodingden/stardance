# frozen_string_literal: true

# One user's all-time Stardance recap, read from existing records. The page
# that shows it is fragment cached, so this runs once per user per half hour.
class User::Wrapped
  attr_reader :user

  def initialize(user)
    @user = user
  end

  # Stardust earned per ledger category, biggest first: { "Ship payouts" => 300 }
  def earnings
    @earnings ||= ledger_totals.except(*LedgerEntry::REFUND_LEDGERABLE_TYPES)
                               .group_by { |type, _| LedgerEntry.category_key_for(type) }
                               .to_h { |key, rows| [ LedgerEntry::CATEGORIES.dig(key, :label), rows.sum { |_, totals| totals[:earned] } ] }
                               .select { |_, amount| amount.positive? }
                               .sort_by { |_, amount| -amount }.to_h
  end

  def total_earned = earnings.values.sum

  def total_spent = ledger_totals.values.sum { |totals| totals[:spent] }

  def shop_spent = ledger_totals.dig(ShopOrder.name, :spent).to_i

  def orders
    @orders ||= user.shop_orders.worth_counting.to_a
  end

  def biggest_purchase = orders.max_by(&:total_cost_with_modifiers)

  def devlog_count = devlogs.sum { |_, count, _| count }

  def devlog_hours = devlogs.sum { |_, _, seconds| seconds.to_i } / 1.hour.to_f

  def top_devlog_project = projects.find { |project| project.id == devlogs.max_by { |_, _, seconds| seconds.to_i }&.first }

  # [project, stardust from its ship payouts and virality], best first.
  def shipped_projects
    @shipped_projects ||= projects.select(&:shipped?)
                                  .map { |project| [ project, project_stardust.fetch(project.id, 0) ] }
                                  .sort_by { |_, stardust| -stardust }
  end

  def super_stars = projects.count(&:marked_fire_at)

  def leaderboard_rank
    User.on_leaderboard.total_earned_rank_for(user) if User.on_leaderboard.exists?(user.id)
  end

  def leaderboard_size
    Rails.cache.fetch("wrapped/leaderboard_size", expires_in: 10.minutes) { User.on_leaderboard.count }
  end

  private

  # { ledgerable_type => { earned:, spent: } } in one grouped query.
  def ledger_totals
    @ledger_totals ||= user.ledger_entries.group(:ledgerable_type)
                           .pluck(:ledgerable_type, Arel.sql("SUM(amount) FILTER (WHERE amount > 0)"), Arel.sql("-SUM(amount) FILTER (WHERE amount < 0)"))
                           .to_h { |type, earned, spent| [ type, { earned: earned.to_i, spent: spent.to_i } ] }
  end

  def projects
    @projects ||= user.projects.to_a
  end

  # [project_id, count, seconds] for the devlogs this user wrote.
  def devlogs
    @devlogs ||= Post.of_devlogs(join: true)
                     .where(user_id: user.id, project_id: projects.map(&:id), post_devlogs: { deleted_at: nil })
                     .group(:project_id)
                     .pluck(:project_id, Arel.sql("COUNT(*)"), Arel.sql("SUM(post_devlogs.duration_seconds)"))
  end

  def project_stardust
    @project_stardust ||= begin
      ships = Post::ShipEvent.joins(:post, :ledger_entries).where(ledger_entries: { user_id: user.id }).group("posts.project_id").sum("ledger_entries.amount")
      virality = user.ledger_entries.earnings.where(ledgerable_type: Project.name).group(:ledgerable_id).sum(:amount)
      ships.merge(virality) { |_, ship, viral| ship + viral }
    end
  end
end
