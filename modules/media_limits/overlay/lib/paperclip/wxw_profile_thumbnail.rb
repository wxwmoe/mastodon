# frozen_string_literal: true

module Paperclip
  class WxwProfileThumbnail < LazyThumbnail
    private

    def needs_different_geometry?
      return super unless @attachment.name == :avatar

      !@current_geometry.square? || @current_geometry.width > @target_geometry.width
    end

    def animation_scale
      return super unless @attachment.name == :avatar

      short_side = [@current_geometry.width, @current_geometry.height].min
      [@target_geometry.width.to_f / short_side, 1].min
    end

    def transformed_image
      crops = @attachment.instance.wxw_profile_image_crops
      if crops && options[:style] == :original && !preserve_animation?
        crop = crops[@attachment.name]
        return web_image(crop) if @attachment.name == :header || !crop.nil?
      end

      if @attachment.name == :avatar
        side = [@target_geometry.width, @current_geometry.width, @current_geometry.height].min
        @target_geometry = Geometry.new(side, side)
      end

      super
    end

    def web_image(crop)
      image = source_image.autorot
      image = image.crop(*crop_box(image, crop)) unless crop.nil?
      width, height = @attachment.name == :avatar ? Account::Avatar::AVATAR_DIMENSIONS : Account::Header::HEADER_DIMENSIONS
      if @attachment.name == :header && crop.nil?
        limit = Account::Header::HEADER_MAX_PIXELS
        return image if image.width * image.height <= limit

        width = Integer.sqrt(limit * image.width / image.height).clamp(1, limit)
        height = Integer.sqrt(limit * image.height / image.width).clamp(1, limit)
      end

      return image if image.width <= width && image.height <= height
      return Vips::Image.thumbnail(@file.path, width, height: height, size: :down) if crop.nil?

      image.thumbnail_image(width, height: height, size: :down)
    end

    def crop_box(image, crop)
      if crop.respond_to?(:each_pair)
        x, y, width, height = %i(x y width height).map { |key| Integer(crop[key].to_s, 10, exception: false) }
        if x && y && width && height && x >= 0 && y >= 0 && width.positive? && height.positive? &&
           x + width <= image.width && y + height <= image.height
          return [x, y, width, height] unless @attachment.name == :avatar

          side = [width, height].min
          return [x + ((width - side) / 2), y + ((height - side) / 2), side, side]
        end
      end

      @attachment.instance.errors.add(@attachment.name, :invalid)
      raise ActiveRecord::RecordInvalid, @attachment.instance
    end

    def source_image
      @source_image ||= Vips::Image.new_from_file(@file.path, access: :sequential)
    end

    def save_options
      result = super.merge(keep: :icc)
      return result unless @current_format.downcase == '.png'

      # libvips expands palette indices while decoding and otherwise writes truecolor PNG.
      result[:bitdepth] = source_image.get('bits-per-sample') if source_image.get_typeof('bits-per-sample').positive?
      result[:palette] = true if source_image.get_typeof('palette').positive? && source_image.get('palette') == 1
      result
    end
  end
end
