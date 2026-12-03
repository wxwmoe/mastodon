# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Account, :attachment_processing do
  [
    [:avatar, [1200, 960], [800, 800]],
    [:avatar, [800, 320], [320, 320]],
    [:avatar, [320, 200], [200, 200]],
    [:avatar, [128, 128], [128, 128]],
    [:header, [3600, 1200], [3000, 1000]],
    [:header, [900, 300], [900, 300]],
    [:header, [2400, 1800], [2000, 1500]],
  ].each do |attachment, input, output|
    context "with a #{input.join('×')} #{attachment}" do
      let(:png) { Vips::Image.black(*input).write_to_buffer('.png') }

      it "stores the local upload at #{output.join('×')}" do
        account = Fabricate(:account, attachment => "data:image/png;base64,#{Base64.strict_encode64(png)}")
        expect(FastImage.size(account.public_send(attachment).path)).to eq(output)
      end

      it "caches the remote download at #{output.join('×')}" do
        url = "https://remote.example/#{attachment}.png"
        stub_request(:get, url).to_return(headers: { 'Content-Type' => 'image/png' }, body: png)

        account = Fabricate(:account, domain: 'remote.example', "#{attachment}_remote_url": url)
        expect(FastImage.size(account.public_send(attachment).path)).to eq(output)
      end
    end
  end

  it 'keeps a small animated avatar and its static preview at their native size' do
    account = Fabricate(:account, avatar: attachment_fixture('avatar.gif'))

    expect(FastImage.size(account.avatar.path)).to eq([128, 128])
    expect(Vips::Image.new_from_file(account.avatar.path).get('n-pages')).to be > 1
    expect(FastImage.size(account.avatar.path(:static))).to eq([128, 128])
  end

  [[1000, 600, 600], [1080, 840, 800]].each do |width, height, side|
    it "uses the short edge for a #{width}×#{height} GIF avatar and its static preview" do
      with_gif(width, height) do |file|
        account = Fabricate(:account, avatar: file)
        expect(FastImage.size(account.avatar.path)).to eq([side, side])
        expect(FastImage.size(account.avatar.path(:static))).to eq([side, side])
        expect(Vips::Image.new_from_file(account.avatar.path).get('n-pages')).to be > 1
      end
    end
  end

  it 'accepts an animated banner at the original GIF pixel limit' do
    with_gif(1280, 720) do |file|
      account = Fabricate(:account, header: file)

      expect(FastImage.size(account.header.path)).to eq([1280, 720])
      expect(Vips::Image.new_from_file(account.header.path).get('n-pages')).to be > 1
    end
  end

  it 'rejects an oversized GIF before resizing it' do
    with_gif(1281, 720) do |file|
      expect { Fabricate.build(:account, header: file) }.to raise_error(Mastodon::DimensionsValidationError)
    end
  end

  def with_gif(width, height)
    Tempfile.create(['profile', '.gif']) do |file|
      source = Rails.root.join('spec', 'fixtures', 'files', 'avatar.gif').to_s
      ffmpeg = Terrapin::CommandLine.new(Rails.configuration.x.ffmpeg_binary, '-v error -i :input -vf :scale -frames:v 2 -y :output')
      ffmpeg.run(input: source, scale: "scale=#{width}:#{height}", output: file.path)
      yield file
    end
  end
end
