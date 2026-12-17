# A saved assessment: the snapshot an Assessor produced, with the policy it
# ran under. Immutable once saved -- recalculating creates a new record -- and
# visible to its creator only, never to the rest of the family.
module Zakat
  class Assessment < ApplicationRecord
    belongs_to :family
    belongs_to :created_by, class_name: "User"

    validates :assessed_on, :policy_id, :policy_version, presence: true
    validates :completeness, inclusion: { in: COMPLETENESS_STATES }

    scope :created_by_user, ->(user) { where(created_by: user) }
    scope :newest_first, -> { order(created_at: :desc) }

    def self.record!(user:, as_of: Date.current, policy: Policy.current)
      snapshot = Assessor.new(user: user, as_of: as_of, policy: policy).call.to_snapshot

      create!(
        family: user.family,
        created_by: user,
        assessed_on: as_of,
        policy_id: policy.id,
        policy_version: policy.version,
        completeness: snapshot["completeness"],
        snapshot: snapshot
      )
    end

    # Rows go only with their family or creator, through the database's
    # cascading foreign keys; the application never edits or destroys one.
    def readonly?
      persisted?
    end
  end
end
