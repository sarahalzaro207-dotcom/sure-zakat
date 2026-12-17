class Zakat::AssessmentsController < ApplicationController
  before_action :require_preview_features!

  def index
    @assessments = assessments.newest_first
    @breadcrumbs = [ [ t("breadcrumbs.home"), root_path ], [ t("zakat.show.title"), zakat_path ], [ t(".title"), nil ] ]
  end

  # Creator-only: another member of the same family gets a 404, not the snapshot.
  def show
    @assessment = assessments.find(params[:id])
    @breadcrumbs = [ [ t("breadcrumbs.home"), root_path ], [ t("zakat.show.title"), zakat_path ], [ t(".title"), nil ] ]
  end

  def create
    assessment = Zakat::Assessment.record!(user: Current.user)
    redirect_to zakat_assessment_path(assessment), notice: t(".saved")
  end

  private
    def assessments
      Zakat::Assessment.created_by_user(Current.user)
    end
end
