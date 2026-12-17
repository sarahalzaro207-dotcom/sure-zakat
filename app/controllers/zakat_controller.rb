class ZakatController < ApplicationController
  before_action :require_preview_features!

  # A live assessment of the current user's accounts as of today. Nothing is
  # saved; the user can save a snapshot from here.
  def show
    @snapshot = Zakat::Assessor.new(user: Current.user).call.to_snapshot
    @saved_count = Zakat::Assessment.created_by_user(Current.user).count
    @breadcrumbs = [ [ t("breadcrumbs.home"), root_path ], [ t(".title"), nil ] ]
  end
end
