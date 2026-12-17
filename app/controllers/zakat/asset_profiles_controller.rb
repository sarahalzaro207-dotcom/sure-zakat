class Zakat::AssetProfilesController < ApplicationController
  before_action :require_preview_features!
  before_action :set_account
  before_action :set_profile

  def edit
  end

  def update
    if @profile.update(profile_params)
      redirect_to zakat_path, notice: t(".saved", name: @account.name)
    else
      render :edit, status: :unprocessable_entity
    end
  end

  private
    # Only accounts that count in the user's own finances -- the same set the
    # assessment reads -- and only types whose underlying asset can be
    # described; anything else is a 404.
    def set_account
      @account = Current.user.finance_accounts
                             .where(accountable_type: Zakat::AssetProfile::DESCRIBABLE_TYPES)
                             .find(params[:account_id])
    end

    def set_profile
      @profile = Zakat::AssetProfile.find_or_initialize_by(account: @account, user: Current.user)
    end

    def profile_params
      permitted = params.require(:zakat_asset_profile).permit(
        :purpose, :acquisition_method, :trade_intention_at_acquisition, :ownership_percentage, :held_since,
        :metal, :metal_form, :gross_weight, :non_metal_weight, :weight_unit, :karat, :fineness
      )
      # "Unknown" stays nil rather than becoming false.
      permitted[:trade_intention_at_acquisition] = permitted[:trade_intention_at_acquisition].presence if permitted.key?(:trade_intention_at_acquisition)
      unless @account.accountable_type.in?(Zakat::AssetProfile::METAL_CAPABLE_TYPES)
        permitted = permitted.except(:metal, :metal_form, :gross_weight, :non_metal_weight, :weight_unit, :karat, :fineness)
      end
      permitted
    end
end
