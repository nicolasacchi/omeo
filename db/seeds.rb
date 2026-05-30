# Brand defaults
[
  { brand: "Boiron", tube_type: "granules", estimated_granules: 80 },
  { brand: "Boiron", tube_type: "globuli", estimated_granules: 200 },
  { brand: "Cemon Dynamis", tube_type: "granules", estimated_granules: 80 },
  { brand: "Cemon Dynamis", tube_type: "globuli", estimated_granules: 200 },
  { brand: "UNDA", tube_type: "granules", estimated_granules: 80 },
  { brand: "UNDA", tube_type: "globuli", estimated_granules: 200 },
  { brand: "Lehning", tube_type: "granules", estimated_granules: 80 },
  { brand: "Weleda", tube_type: "granules", estimated_granules: 80 },
  { brand: "Weleda", tube_type: "globuli", estimated_granules: 200 },
  { brand: "DHU", tube_type: "granules", estimated_granules: 80 },
  { brand: "DHU", tube_type: "globuli", estimated_granules: 200 },
  { brand: "Heel", tube_type: "granules", estimated_granules: 80 },
  { brand: "Serolab", tube_type: "granules", estimated_granules: 80 },
  { brand: "Similia", tube_type: "granules", estimated_granules: 80 },
  { brand: "Reckeweg", tube_type: "granules", estimated_granules: 80 },
  { brand: "Schwabe", tube_type: "granules", estimated_granules: 80 },
  { brand: "Default", tube_type: "granules", estimated_granules: 80 },
  # Globuli fallback so brands without a brand-specific globuli row still
  # estimate ~200 (globuli tubes) rather than dropping to the 80g granules default.
  { brand: "Default", tube_type: "globuli", estimated_granules: 200 }
].each do |attrs|
  BrandDefault.find_or_create_by!(brand: attrs[:brand], tube_type: attrs[:tube_type]) do |bd|
    bd.estimated_granules = attrs[:estimated_granules]
  end
end

# Demo data for development
if Rails.env.development?
  family = Family.find_or_create_by!(name: "Demo Family")

  user = User.find_or_create_by!(email: "demo@remedium.test") do |u|
    u.password = "password123"
    u.family = family
  end
  user.update!(family: family) if user.family.nil?

  %w[Marco Sofia Elena].each do |name|
    FamilyMember.find_or_create_by!(family: family, name: name)
  end

  [
    { name: "Belladonna", potency: "30", scale: "CH", total: 80, remaining: 65, brands: "Boiron" },
    { name: "Arnica Montana", potency: "9", scale: "CH", total: 80, remaining: 45, brands: "Boiron" },
    { name: "Nux Vomica", potency: "200", scale: "K", total: 80, remaining: 12, brands: "Cemon Dynamis" },
    { name: "Pulsatilla", potency: "30", scale: "CH", total: 160, remaining: 120, brands: "Boiron, Cemon Dynamis" },
    { name: "Ignatia Amara", potency: "MK", scale: "K", total: 80, remaining: 80, brands: "UNDA" },
    { name: "Lycopodium", potency: "200", scale: "CH", total: 80, remaining: 8, brands: "Boiron" }
  ].each do |attrs|
    Remedy.find_or_create_by!(family: family, name: attrs[:name], potency: attrs[:potency], scale: attrs[:scale]) do |r|
      r.total_granules = attrs[:total]
      r.remaining_granules = attrs[:remaining]
      r.brands = attrs[:brands]
    end
  end
end
