# frozen_string_literal: true

require_relative "candidate_image_extractor"
require_relative "image_size"

module SchoolBell
  module Ingestion
    # Chooses which of a page's images to send to the AI. The page rarely gives
    # their sizes, so each one is judged by its own size once it is downloaded.
    module ImagePicker
      MAX_IMAGES = 6
      # A banner or a heading drawn as a picture: over three times as wide as it is
      # high, or the other way round.
      STRIP_RATIO = 3.0
      # Cameras and phones take 4:3 photos. Flyers are nearly always another shape.
      PHOTO_RATIO = 4 / 3.0
      PHOTO_TOLERANCE = 0.015

      module_function

      # Yields each address to download it, until there are enough flyers. Photos only
      # fill the places left over, so that few photos of children are sent. The images
      # come back in page order.
      def pick(addresses)
        flyers = []
        photos = []
        addresses.each_with_index do |address, position|
          break if flyers.size == MAX_IMAGES

          image = yield(address)
          kind = kind_of_image(image[:data]) if image
          flyers << [position, image] if kind == :flyer
          photos << [position, image] if kind == :photo && photos.size < MAX_IMAGES
        end
        (flyers + photos.first(MAX_IMAGES - flyers.size)).sort_by(&:first).map(&:last)
      end

      # An image that doesn't state its size counts as a flyer, so that nothing is
      # lost because of an unusual file.
      def kind_of_image(data)
        size = ImageSize.read(data)
        return :flyer unless size

        short, long = size.minmax
        ratio = long.fdiv(short)
        return :decoration if long < CandidateImageExtractor::MIN_IMAGE_DIMENSION || ratio > STRIP_RATIO

        (ratio - PHOTO_RATIO).abs <= PHOTO_RATIO * PHOTO_TOLERANCE ? :photo : :flyer
      end
      private_class_method :kind_of_image
    end
  end
end
