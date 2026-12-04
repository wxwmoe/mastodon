# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Remote image limits' do
  [
    [:custom_emoji, :image, 256.kilobytes, 2.megabytes],
    [:account, :avatar, 8.megabytes, 16.megabytes],
    [:account, :header, 8.megabytes, 16.megabytes],
  ].each do |fabricator, attachment, local_limit, remote_limit|
    describe "#{fabricator} #{attachment}" do
      let(:record) { Fabricate.build(fabricator, domain: domain) }
      let(:domain) { 'remote.example' }
      let(:url) { "https://remote.example/#{attachment}.png" }

      { local: [nil, local_limit], remote: ['remote.example', remote_limit] }.each do |origin, (domain, limit)|
        context "when #{origin}" do
          let(:domain) { domain }

          it 'validates the appropriate size boundary' do
            record.public_send(:"#{attachment}=", attachment_fixture('emojo.png'))
            record.public_send(:"#{attachment}_file_size=", limit - 1)

            expect(record).to be_valid

            record.public_send(:"#{attachment}_file_size=", limit + 1)

            expect(record).to_not be_valid
            expect(record.errors[:"#{attachment}_file_size"]).to be_present
          end
        end
      end

      it 'downloads and accepts files above the local limit up to the remote boundary' do
        stub_request(:get, url).to_return(body: padded_image(remote_limit - 1))

        record.public_send(:"#{attachment}_remote_url=", url)

        expect(record.public_send(:"#{attachment}_file_size")).to eq(remote_limit - 1)
        expect(record).to be_valid
        expect(a_request(:get, url)).to have_been_made.once
      end

      it 'rejects an oversized download even without Content-Length' do
        stub_request(:get, url).to_return(body: padded_image(remote_limit + 1))

        record.public_send(:"#{attachment}_remote_url=", url)

        expect(record.public_send(attachment)).to be_blank
        expect(a_request(:get, url)).to have_been_made.once
      end

      context 'when downloading an animated GIF', :attachment_processing do
        let(:url) { "https://remote.example/#{attachment}.gif" }

        it 'accepts the remote canvas limit' do
          stub_request(:get, url).to_return(headers: { 'Content-Type' => 'image/gif' }, body: gif(5000, 3000))
          record.public_send(:"#{attachment}_remote_url=", url)

          expect(record.public_send(:"#{attachment}_content_type")).to eq('image/gif')
          expect(record).to be_valid
        end

        it 'rejects a canvas above the remote limit before resizing' do
          stub_request(:get, url).to_return(headers: { 'Content-Type' => 'image/gif' }, body: gif(5000, 3002))
          record.public_send(:"#{attachment}_remote_url=", url)

          expect(record.public_send(attachment)).to be_blank
        end
      end
    end
  end

  it 'keeps copied remote emoji within the local upload limit' do
    emoji = Fabricate.build(:custom_emoji, domain: 'remote.example')
    url = 'https://remote.example/emoji.png'
    stub_request(:get, url).to_return(body: padded_image(256.kilobytes))
    emoji.image_remote_url = url
    emoji.save!

    expect { emoji.copy! }.to raise_error(ActiveRecord::RecordInvalid)
    expect(CustomEmoji.local.where(shortcode: emoji.shortcode)).to be_empty
  end

  it 'applies the local GIF canvas limit when copying a small remote file', :attachment_processing do
    url = 'https://remote.example/emoji.gif'
    bytes = gif(1000, 976)
    expect(bytes.bytesize).to be < CustomEmoji::LIMIT
    stub_request(:get, url).to_return(headers: { 'Content-Type' => 'image/gif' }, body: bytes)
    emoji = Fabricate.build(:custom_emoji, domain: 'remote.example')
    emoji.image_remote_url = url
    emoji.save!

    expect(FastImage.size(emoji.image.path)).to eq([1000, 976])
    expect { emoji.copy! }.to raise_error(Mastodon::DimensionsValidationError, /1000x976/)
    expect(CustomEmoji.local.where(shortcode: emoji.shortcode)).to be_empty
  end

  it 'keeps ordinary remote GIF attachments at the upstream canvas limit', :attachment_processing do
    url = 'https://remote.example/attachment.gif'
    stub_request(:get, url).to_return(headers: { 'Content-Type' => 'image/gif' }, body: gif(1000, 976))
    media = MediaAttachment.new(remote_url: url)
    media.download_file!

    expect(media.file).to be_blank
    expect(a_request(:get, url)).to have_been_made.once
  end

  def gif(width, height)
    Tempfile.create(['remote', '.gif']) do |file|
      source = Rails.root.join('spec', 'fixtures', 'files', 'avatar.gif').to_s
      ffmpeg = Terrapin::CommandLine.new(Rails.configuration.x.ffmpeg_binary, '-v error -i :source -vf :filter -frames:v 2 -y :output')
      ffmpeg.run(source: source, filter: "scale=4:4,format=monob,scale=#{width}:#{height}:flags=neighbor", output: file.path)
      File.binread(file.path)
    end
  end

  def padded_image(size)
    Rails.root.join('spec', 'fixtures', 'files', 'emojo.png').binread.ljust(size, "\0")
  end
end
