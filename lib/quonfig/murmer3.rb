# frozen_string_literal: true

class Murmur3
  ## MurmurHash3 was written by Austin Appleby, and is placed in the public
  ## domain. The author hereby disclaims copyright to this source code.

  MASK32 = 0xffffffff

  # (a * c) & MASK32 for 32-bit +a+ and +c+, computed in two 16-bit halves
  # of +c+ so no intermediate leaves Fixnum range (a full 32x32 product is
  # a Bignum allocation on every multiply).
  def self.mul32(a, c)
    ((a * (c & 0xffff)) + (((a * (c >> 16)) & 0xffff) << 16)) & MASK32
  end

  def self.murmur3_32_rotl(x, r)
    ((x << r) | (x >> (32 - r))) & MASK32
  end

  def self.murmur3_32_fmix(h)
    h &= MASK32
    h ^= h >> 16
    h = mul32(h, 0x85ebca6b)
    h ^= h >> 13
    h = mul32(h, 0xc2b2ae35)
    h ^ (h >> 16)
  end

  def self.murmur3_32__mmix(k1)
    k1 = mul32(k1, 0xcc9e2d51)
    k1 = murmur3_32_rotl(k1, 15)
    mul32(k1, 0x1b873593)
  end

  # Hashes the string's BYTES (UTF-8 for any normal Ruby string), like every
  # other Quonfig SDK. Using the character count instead of the byte count put
  # non-ASCII input in the wrong tail/length mix (qfg-1mvb).
  def self.murmur3_32(str, seed = 0)
    bytes = str.b
    h1 = seed
    numbers = bytes.unpack('V*C*')
    tailn = bytes.bytesize % 4
    tail = numbers.slice!(numbers.size - tailn, tailn)
    numbers.each do |k1|
      h1 ^= murmur3_32__mmix(k1)
      h1 = murmur3_32_rotl(h1, 13)
      h1 = ((h1 * 5) + 0xe6546b64) & MASK32
    end

    unless tail.empty?
      k1 = 0
      tail.reverse_each do |c1|
        k1 = (k1 << 8) | c1
      end
      h1 ^= murmur3_32__mmix(k1)
    end

    h1 ^= bytes.bytesize
    murmur3_32_fmix(h1)
  end
end
