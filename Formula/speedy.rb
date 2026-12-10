class Speedy < Formula
  desc "Internet speed test for the terminal, with a live speedometer"
  homepage "https://github.com/mwala-zm/speed"
  head "https://github.com/mwala-zm/speed.git", branch: "main"

  depends_on "zig" => :build

  def install
    system "zig", "build", *std_zig_args(release_mode: :safe)
  end

  test do
    assert_match "speedy #{version}", shell_output("#{bin}/speedy --version") if build.stable?
    assert_match "usage: speedy", shell_output("#{bin}/speedy --help 2>&1")
  end
end
