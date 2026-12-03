# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Profile image uploads', :attachment_processing do
  include_context 'with API authentication', oauth_scopes: 'write:accounts'

  let(:profile) { '/api/v1/profile' }
  let(:image) { Vips::Image.black(120, 60) }
  let(:png) { image.write_to_buffer('.png') }

  def uploaded_image(bytes, format = 'png')
    Rack::Test::UploadedFile.new(StringIO.new(bytes), "image/#{format}", original_filename: "photo.#{format}")
  end

  def upload(path, name, bytes, format: 'png', **params)
    patch path, params: params.merge(name => uploaded_image(bytes, format)), headers: headers
  end

  ['/api/v1/profile', '/api/v1/accounts/update_credentials'].each do |path|
    it "checks the original byte size before processing on #{path}" do
      upload(path, :avatar, png.ljust(8.megabytes, "\0"))
      expect(response).to have_http_status(:success)
      previous = user.account.reload.avatar_file_name
      expect(previous).to be_present

      upload(path, :avatar, png.ljust(8.megabytes + 1, "\0"))
      expect(response).to have_http_status(422)
      expect(user.account.reload.avatar_file_name).to eq(previous)
    end

    it "checks the actual saved byte size on #{path}" do
      upload(path, :header, png)
      expect(response).to have_http_status(:success)
      previous = user.account.reload.header_file_name

      xy = Vips::Image.xyz(300, 100)
      compact = xy[0].bandjoin([xy[1], xy[0] + xy[1]]).cast(:uchar).write_to_buffer('.png', filter: :all, compression: 9, keep: :none)
      stub_const('Account::Header::HEADER_LIMIT', compact.bytesize)
      upload(path, :header, compact)
      expect(response).to have_http_status(422)
      expect(response.parsed_body.dig('details', 'header_file_size')).to include(a_hash_including('error' => 'ERR_LESS_THAN_OR_EQUAL_TO'))
      expect(user.account.reload.header_file_name).to eq(previous)
    end

    { avatar: :header, header: :avatar }.each do |oversized, valid|
      it "reports only the oversized #{oversized} when both images are submitted on #{path}" do
        stub_const('Attachmentable::MAX_MATRIX_LIMIT', 7100)
        upload(path, oversized, png, valid => uploaded_image(Vips::Image.black(16, 16).write_to_buffer('.png')))

        expect(response).to have_http_status(422)
        expect(response.parsed_body.fetch('details').keys).to contain_exactly(oversized.to_s)
        expect(user.account.reload).to have_attributes(avatar_file_name: nil, header_file_name: nil)
      end
    end
  end

  it 'keeps the entire web banner when the crop box was untouched' do
    upload(profile, :header, png)
    expect(response).to have_http_status(:success)
    expect(FastImage.size(user.account.reload.header.path)).to eq([120, 60])
  end

  [[120, 60, 30, 0], [60, 120, 0, 30]].each do |width, height, left, top|
    it "takes the centered square of a #{width}×#{height} web avatar at its original resolution" do
      xy = Vips::Image.xyz(width, height)
      source = xy[0].bandjoin([xy[1], 0]).cast(:uchar).copy(interpretation: :srgb)
      upload(profile, :avatar, source.write_to_buffer('.png'))
      expect(response).to have_http_status(:success)
      result = Vips::Image.new_from_file(user.account.reload.avatar.path)
      expect([result.width, result.height]).to eq([60, 60])
      expect(result.getpoint(0, 0)).to eq([left, top, 0])
      expect(result.getpoint(59, 59)).to eq([left + 59, top + 59, 0])
    end
  end

  it 'crops the requested part of the original avatar before resizing it' do
    left = Vips::Image.black(900, 900).new_from_image([255, 0, 0])
    right = left.new_from_image([0, 0, 255])
    source = left.join(right, :horizontal).copy(interpretation: :srgb).write_to_buffer('.png')
    [[300, 300], [900, 800]].each do |selection, saved|
      upload(profile, :avatar, source, wxw_avatar_crop: { x: 900, y: 0, width: selection, height: selection })
      expect(response).to have_http_status(:success)
      result = Vips::Image.new_from_file(user.account.reload.avatar.path)
      expect([result.width, result.height]).to eq([saved, saved])
      expect(result.getpoint(0, 0)).to eq([0, 0, 255])
      expect(result.getpoint(saved - 1, saved - 1)).to eq([0, 0, 255])
    end
  end

  it 'scales a full 3:1 web banner to precisely 3000×1000' do
    upload(profile, :header, Vips::Image.black(4998, 1666).write_to_buffer('.png'))
    expect(response).to have_http_status(:success)
    expect(FastImage.size(user.account.reload.header.path)).to eq([3000, 1000])
  end

  it 'crops at original pixel coordinates, keeps indexed transparency and does not enlarge the selection' do
    left = image.new_from_image([255, 0, 0, 0])
    right = image.new_from_image([0, 0, 255, 255])
    input = left.join(right, :horizontal).copy(interpretation: :srgb).write_to_buffer('.png', palette: true, bitdepth: 4)
    upload(profile, :header, input, wxw_header_crop: { x: 112, y: 8, width: 60, height: 20 })
    expect(response).to have_http_status(:success)
    path = user.account.reload.header.path
    expect(File.binread(path, 2, 24).bytes).to eq([4, 3])
    result = Vips::Image.new_from_file(path)
    expect([result.width, result.height]).to eq([60, 20])
    expect(result.getpoint(0, 0).last).to eq(0)
    expect(result.getpoint(59, 19)).to eq([0, 0, 255, 255])
  end

  it 'scales the short edge of a large web avatar to 800 before cropping, clearing private source metadata' do
    photo = Vips::Image.black(1600, 1000).mutate do |metadata|
      metadata.set_type!(GObject::GSTR_TYPE, 'png-comment-0-Description', 'private description')
    end
    source = photo.write_to_buffer('.png')
    expect(Vips::Image.new_from_buffer(source, '').get('png-comment-0-Description')).to eq('private description')
    upload(profile, :avatar, source)
    expect(response).to have_http_status(:success)
    result = Vips::Image.new_from_file(user.account.reload.avatar.path)
    expect([result.width, result.height]).to eq([800, 800])
    expect(result.get_fields.grep(/Description/)).to be_empty
  end

  it 'interprets crop coordinates after applying JPEG orientation' do
    photo = image.mutate { |metadata| metadata.set_type!(GObject::GINT_TYPE, 'orientation', 6) }
    source = photo.write_to_buffer('.jpg')
    expect(Vips::Image.new_from_buffer(source, '').get('orientation')).to eq(6)
    upload(profile, :avatar, source, format: 'jpeg', wxw_avatar_crop: { x: 0, y: 80, width: 30, height: 30 })
    expect(response).to have_http_status(:success)
    expect(FastImage.size(user.account.reload.avatar.path)).to eq([30, 30])
  end

  it 'rejects a malformed or out-of-bounds selection without replacing the image' do
    upload(profile, :avatar, png)
    expect(response).to have_http_status(:success)
    previous = user.account.reload.avatar_file_name
    ['bad', { x: 100, y: 0, width: 32, height: 32 }].each do |crop|
      upload(profile, :avatar, png, wxw_avatar_crop: crop)
      expect(response).to have_http_status(422)
      expect(user.account.reload.avatar_file_name).to eq(previous)
    end
  end
end
