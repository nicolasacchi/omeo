class RemedyDictionary
  # Comprehensive list of homeopathic remedy names from standard pharmacopoeia
  # Sources: Boericke's Materia Medica, Boiron/UNDA/Cemon catalogs, Kent's Repertory
  REMEDIES = Set.new(%w[
    Abies\ Canadensis
    Abies\ Nigra
    Abrotanum
    Absinthium
    Acalypha\ Indica
    Aceticum\ Acidum
    Aconitum\ Napellus
    Actaea\ Racemosa
    Actaea\ Spicata
    Adonis\ Vernalis
    Aesculus\ Hippocastanum
    Aethusa\ Cynapium
    Agaricus\ Muscarius
    Agnus\ Castus
    Agraphis\ Nutans
    Ailanthus\ Glandulosa
    Aletris\ Farinosa
    Allium\ Cepa
    Allium\ Sativum
    Aloe\ Socotrina
    Alumen
    Alumina
    Alumina\ Silicata
    Ambra\ Grisea
    Ammoniacum\ Gummi
    Ammonium\ Benzoicum
    Ammonium\ Bromatum
    Ammonium\ Carbonicum
    Ammonium\ Causticum
    Ammonium\ Muriaticum
    Ammonium\ Phosphoricum
    Amylenum\ Nitrosum
    Anacardium\ Orientale
    Anantherum\ Muricatum
    Angustura\ Vera
    Antimonium\ Arsenicicum
    Antimonium\ Crudum
    Antimonium\ Sulphuratum\ Aureum
    Antimonium\ Tartaricum
    Antipyrinum
    Apis\ Mellifica
    Apocynum\ Cannabinum
    Aralia\ Racemosa
    Aranea\ Diadema
    Argentum\ Metallicum
    Argentum\ Nitricum
    Arnica\ Montana
    Arsenicum\ Album
    Arsenicum\ Hydrogenisatum
    Arsenicum\ Iodatum
    Arsenicum\ Metallicum
    Arsenicum\ Sulphuratum\ Flavum
    Artemisia\ Vulgaris
    Arum\ Dracontium
    Arum\ Maculatum
    Arum\ Triphyllum
    Arundo\ Mauritanica
    Asa\ Foetida
    Asarum\ Europaeum
    Asclepias\ Tuberosa
    Asparagus\ Officinalis
    Asterias\ Rubens
    Astragalus\ Menziesii
    Aurum\ Arsenicicum
    Aurum\ Iodatum
    Aurum\ Metallicum
    Aurum\ Muriaticum
    Aurum\ Muriaticum\ Natronatum
    Aurum\ Sulphuratum
    Avena\ Sativa
    Bacillinum
    Badiaga
    Baptisia\ Tinctoria
    Baryta\ Acetica
    Baryta\ Carbonica
    Baryta\ Iodata
    Baryta\ Muriatica
    Belladonna
    Bellis\ Perennis
    Benzoicum\ Acidum
    Berberis\ Aquifolium
    Berberis\ Vulgaris
    Bismuthum\ Subnitricum
    Blatta\ Orientalis
    Boletus\ Laricis
    Borax
    Bothrops\ Lanceolatus
    Bovista
    Bromium
    Bryonia
    Bufo\ Rana
    Cactus\ Grandiflorus
    Cadmium\ Sulphuratum
    Caladium\ Seguinum
    Calcarea\ Arsenicosa
    Calcarea\ Carbonica
    Calcarea\ Fluorica
    Calcarea\ Iodata
    Calcarea\ Phosphorica
    Calcarea\ Silicata
    Calcarea\ Sulphurica
    Calendula\ Officinalis
    Caltha\ Palustris
    Camphora
    Cannabis\ Indica
    Cannabis\ Sativa
    Cantharis
    Capsicum\ Annuum
    Carbo\ Animalis
    Carbo\ Vegetabilis
    Carboneum
    Carboneum\ Sulphuratum
    Carcinosinum
    Carduus\ Marianus
    Carlsbad
    Cascarilla
    Castoreum
    Caulophyllum\ Thalictroides
    Causticum
    Ceanothus\ Americanus
    Cedron
    Cenchris\ Contortrix
    Cephalanthus\ Occidentalis
    Cereus\ Bonplandii
    Cereus\ Serpentinus
    Chamomilla
    Chelidonium\ Majus
    Chelone\ Glabra
    Chenopodium\ Anthelminticum
    Chimaphila\ Umbellata
    China\ Rubra
    Chininum\ Arsenicosum
    Chininum\ Muriaticum
    Chininum\ Sulphuricum
    Chionanthus\ Virginica
    Chloralum
    Chloroformum
    Cholesterinum
    Chromicum\ Acidum
    Cicuta\ Virosa
    Cimex\ Lectularius
    Cimicifuga\ Racemosa
    Cina
    Cineraria\ Maritima
    Cinnabar
    Cinnamomum
    Cistus\ Canadensis
    Citricum\ Acidum
    Clematis\ Erecta
    Cobaltum\ Metallicum
    Coca
    Coccinella\ Septempunctata
    Cocculus\ Indicus
    Coccus\ Cacti
    Codeinum
    Coffea\ Cruda
    Colchicum\ Autumnale
    Collinsonia\ Canadensis
    Colocynthis
    Comocladia\ Dentata
    Conchiolinum
    Condurango
    Coninum
    Conium\ Maculatum
    Convallaria\ Majalis
    Copaiva
    Corallium\ Rubrum
    Coriaria\ Ruscifolia
    Cornus\ Circinata
    Crataegus\ Oxyacantha
    Crocus\ Sativus
    Crotalus\ Cascavella
    Crotalus\ Horridus
    Croton\ Tiglium
    Cubeba
    Cucurbita\ Pepo
    Culex\ Musca
    Cuprum\ Aceticum
    Cuprum\ Arsenicicum
    Cuprum\ Metallicum
    Curare
    Cyclamen\ Europaeum
    Cypripedium\ Pubescens
    Damiana
    Daphne\ Indica
    Digitalis\ Purpurea
    Dioscorea\ Villosa
    Diphterinum
    Dirca\ Palustris
    Dolichos\ Pruriens
    Doryphora
    Drosera\ Rotundifolia
    Duboisinum
    Dulcamara
    Echinacea\ Angustifolia
    Elaps\ Corallinus
    Elaterium
    Epigea\ Repens
    Epiphegus\ Virginiana
    Equisetum\ Hyemale
    Erechthites\ Hieracifolia
    Eriodictyon\ Californicum
    Eryngium\ Aquaticum
    Eucalyptus\ Globulus
    Eugenia\ Jambos
    Euonymus\ Atropurpureus
    Eupatorium\ Perfoliatum
    Eupatorium\ Purpureum
    Euphorbia\ Lathyris
    Euphorbium
    Euphrasia\ Officinalis
    Fagopyrum\ Esculentum
    Fel\ Tauri
    Ferrum\ Arsenicicum
    Ferrum\ Iodatum
    Ferrum\ Metallicum
    Ferrum\ Muriaticum
    Ferrum\ Phosphoricum
    Ficus\ Religiosa
    Filix\ Mas
    Fluoricum\ Acidum
    Formica\ Rufa
    Fraxinus\ Americana
    Fucus\ Vesiculosus
    Galeocerdo\ Tigrinum
    Galium\ Aparine
    Gambogia
    Gelsemium\ Sempervirens
    Gentiana\ Cruciata
    Gentiana\ Lutea
    Geranium\ Maculatum
    Gettysburg\ Aqua
    Ginkgo\ Biloba
    Ginseng
    Glonoinum
    Gnaphalium\ Polycephalum
    Gossypium\ Herbaceum
    Granatum
    Graphites
    Gratiola\ Officinalis
    Grindelia\ Robusta
    Guaiacum\ Officinale
    Guarana
    Gymnema\ Sylvestre
    Hamamelis\ Virginiana
    Hekla\ Lava
    Helleborus\ Niger
    Helonias\ Dioica
    Hepar\ Sulphuris\ Calcareum
    Hepatica\ Triloba
    Hippomanes
    Hippozaeninum
    Histaminum
    Hura\ Brasiliensis
    Hydrangea\ Arborescens
    Hydrastis\ Canadensis
    Hydrocotyle\ Asiatica
    Hydrocyanicum\ Acidum
    Hydrofluoricum\ Acidum
    Hyoscyamus\ Niger
    Hypericum\ Perforatum
    Iberis\ Amara
    Ignatia\ Amara
    Ilex\ Aquifolium
    Illicium\ Anisatum
    Indium\ Metallicum
    Influenzinum
    Insulinum
    Iodum
    Ipecacuanha
    Iris\ Tenax
    Iris\ Versicolor
    Jaborandi
    Jacaranda\ Caroba
    Jalapa
    Jatropha\ Curcas
    Juglans\ Cinerea
    Juglans\ Regia
    Juncus\ Effusus
    Juniperus\ Communis
    Kalium\ Arsenicosum
    Kalium\ Bichromicum
    Kalium\ Bromatum
    Kalium\ Carbonicum
    Kalium\ Chloricum
    Kalium\ Citricum
    Kalium\ Cyanatum
    Kalium\ Ferrocyanatum
    Kalium\ Iodatum
    Kalium\ Muriaticum
    Kalium\ Nitricum
    Kalium\ Permanganicum
    Kalium\ Phosphoricum
    Kalium\ Sulphuricum
    Kalmia\ Latifolia
    Kamala
    Kreosotum
    Lac\ Caninum
    Lac\ Defloratum
    Lac\ Felinum
    Lachesis\ Mutus
    Lachnanthes\ Tinctoria
    Lacticum\ Acidum
    Lactuca\ Virosa
    Lapis\ Albus
    Lathyrus\ Sativus
    Latrodectus\ Mactans
    Laurocerasus
    Ledum\ Palustre
    Lemna\ Minor
    Leptandra\ Virginica
    Liatris\ Spicata
    Lilium\ Tigrinum
    Limulus\ Cyclops
    Linum\ Catharticum
    Lithium\ Carbonicum
    Lobelia\ Inflata
    Lolium\ Temulentum
    Luesinum
    Lupulus\ Humulus
    Luteinum
    Lycopersicum\ Esculentum
    Lycopodium\ Clavatum
    Lycopus\ Virginicus
    Lyssin
    Magnesia\ Carbonica
    Magnesia\ Muriatica
    Magnesia\ Phosphorica
    Magnesia\ Sulphurica
    Magnetis\ Polus\ Arcticus
    Magnetis\ Polus\ Australis
    Malandrinum
    Mancinella
    Mandragora
    Manganum\ Aceticum
    Manganum\ Metallicum
    Medorrhinum
    Medusa
    Melilotus\ Officinalis
    Menispermum\ Canadense
    Mentha\ Piperita
    Menyanthes\ Trifoliata
    Mephitis\ Putorius
    Mercurius\ Corrosivus
    Mercurius\ Cyanatus
    Mercurius\ Dulcis
    Mercurius\ Iodatus\ Flavus
    Mercurius\ Iodatus\ Ruber
    Mercurius\ Solubilis
    Mercurius\ Sulphuricus
    Mercurius\ Vivus
    Methylene\ Blue
    Mezereum
    Millefolium
    Mimosa\ Pudica
    Mitchella\ Repens
    Morphinum
    Moschus
    Murex\ Purpurea
    Muriaticum\ Acidum
    Mygale\ Lasiodora
    Myrica\ Cerifera
    Myristica\ Sebifera
    Naja\ Tripudians
    Naphthalinum
    Narcissus
    Natrum\ Arsenicosum
    Natrum\ Carbonicum
    Natrum\ Fluoratum
    Natrum\ Muriaticum
    Natrum\ Phosphoricum
    Natrum\ Sulphuricum
    Niccolum\ Metallicum
    Nitri\ Spiritus\ Dulcis
    Nitricum\ Acidum
    Nuphar\ Luteum
    Nux\ Moschata
    Nux\ Vomica
    Ocimum\ Canum
    Oenanthe\ Crocata
    Oleum\ Animale
    Oleum\ Jecoris\ Aselli
    Onosmodium\ Virginianum
    Opium
    Opuntia\ Vulgaris
    Origanum\ Majorana
    Ornithogalum\ Umbellatum
    Osmium
    Oxalicum\ Acidum
    Oxydendrum\ Arboreum
    Ozone
    Paeonia\ Officinalis
    Palladium
    Pancreatinum
    Pareira\ Brava
    Parietaria
    Paris\ Quadrifolia
    Passiflora\ Incarnata
    Paullinia\ Sorbilis
    Pediculus\ Capitis
    Penthorum\ Sedoides
    Petroleum
    Petroselinum\ Sativum
    Phellandrium\ Aquaticum
    Phosphoricum\ Acidum
    Phosphorus
    Physostigma\ Venenosum
    Phytolacca\ Decandra
    Picricum\ Acidum
    Pilocarpinum\ Muriaticum
    Pimenta\ Officinalis
    Pinus\ Sylvestris
    Piper\ Methysticum
    Piper\ Nigrum
    Pix\ Liquida
    Plantago\ Major
    Platina
    Plectranthus\ Fruticosus
    Plumbum\ Iodatum
    Plumbum\ Metallicum
    Podophyllum\ Peltatum
    Polygonum\ Punctatum
    Polytrichum\ Juniperinum
    Populus\ Tremuloides
    Pothos\ Foetidus
    Primula\ Obconica
    Primula\ Veris
    Prinos\ Verticillatus
    Psorinum
    Ptelea\ Trifoliata
    Pulex\ Irritans
    Pulsatilla\ Nigricans
    Pyrethrum\ Parthenium
    Pyrogenium
    Quassia\ Amara
    Radium\ Bromatum
    Ranunculus\ Bulbosus
    Ranunculus\ Sceleratus
    Raphanus\ Sativus
    Ratanhia\ Peruviana
    Rauwolfia\ Serpentina
    Rheum\ Palmatum
    Rhododendron\ Chrysanthum
    Rhus\ Glabra
    Rhus\ Toxicodendron
    Rhus\ Venenata
    Ricinus\ Communis
    Robinia\ Pseudo-acacia
    Rosa\ Damascena
    Rosmarinus\ Officinalis
    Rumex\ Crispus
    Ruta\ Graveolens
    Sabadilla
    Sabina
    Saccharum\ Lactis
    Saccharum\ Officinale
    Salix\ Nigra
    Sambucus\ Nigra
    Sanguinaria\ Canadensis
    Sanguinarinum\ Nitricum
    Sanicula\ Aqua
    Santoninum
    Saponaria\ Officinalis
    Sarracenia\ Purpurea
    Sarsaparilla
    Sassafras\ Officinale
    Scilla\ Maritima
    Scrophularia\ Nodosa
    Scutellaria\ Lateriflora
    Secale\ Cornutum
    Selenium\ Metallicum
    Sempervivum\ Tectorum
    Senecio\ Aureus
    Senega
    Senna
    Sepia\ Officinalis
    Siegesbeckia\ Orientalis
    Silicea\ Terra
    Sinapis\ Nigra
    Sol
    Solidago\ Virgaurea
    Spigelia\ Anthelmia
    Spongia\ Tosta
    Squilla\ Maritima
    Stannum\ Metallicum
    Staphysagria
    Stellaria\ Media
    Sticta\ Pulmonaria
    Stillingia\ Sylvatica
    Stramonium
    Strontium\ Carbonicum
    Strophanthus\ Hispidus
    Strychninum
    Sulphur
    Sulphur\ Iodatum
    Sulphuricum\ Acidum
    Sumbul
    Symphytum\ Officinale
    Syphilinum
    Tabacum
    Tanacetum\ Vulgare
    Taraxacum\ Officinale
    Tarentula\ Cubensis
    Tarentula\ Hispanica
    Taxus\ Baccata
    Tellurium\ Metallicum
    Terebinthinae\ Oleum
    Teucrium\ Marum\ Verum
    Thallium\ Metallicum
    Thea\ Chinensis
    Theridion\ Curassavicum
    Thiosinaminum
    Thuja\ Occidentalis
    Thyroidinum
    Tilia\ Europaea
    Titanium\ Metallicum
    Trillium\ Pendulum
    Trinitrotoluene
    Triticum\ Repens
    Tuberculinum
    Tuberculinum\ Bovinum
    Tuberculinum\ Koch
    Tuberculinum\ Residuum
    Turnera\ Diffusa
    Tussilago\ Farfara
    Upas\ Tiente
    Uranium\ Nitricum
    Urtica\ Urens
    Usnea\ Barbata
    Ustilago\ Maydis
    Uva\ Ursi
    Valeriana\ Officinalis
    Variolinum
    Veratrum\ Album
    Veratrum\ Viride
    Verbascum\ Thapsus
    Viburnum\ Opulus
    Viburnum\ Prunifolium
    Vinca\ Minor
    Viola\ Odorata
    Viola\ Tricolor
    Vipera\ Berus
    Viscum\ Album
    Wyethia\ Helenoides
    X-Ray
    Xanthoxylum\ Fraxineum
    Xerophyllum\ Asphodeloides
    Yohimbinum
    Yucca\ Filamentosa
    Zincum\ Metallicum
    Zincum\ Muriaticum
    Zincum\ Phosphoricum
    Zincum\ Valerianicum
    Zingiber\ Officinale
    Zizia\ Aurea
  ].map(&:freeze)).freeze

  # Where the name ends on a label: the dilution, the maker or the form follows.
  AFTER_NAME = /[\s,(]+(?:\S*\d|(?:CH|K|LM|DH|D|X)\s*\d|(?:MK|XMK|LMK|CM|MM|Boiron|Unda|Cemon|DHU|granul[ie]s?|globul[ie]s?)\b).*\z/i
  # "Magnesia Phosphoricum" is the same slip as a wrong letter.
  LATIN_ENDING = /(?:um|us|on|a)\z/

  class << self
    # The stored name for a complete name or a known abbreviation or variant,
    # ignoring case and spaces; nil for anything that would have to be guessed.
    def exact(text)
      BY_KEY[key(text.to_s)]
    end

    # The remedy a written name means, nil when that isn't certain: a fragment of
    # several names, or a name we don't know. Words we don't know are never
    # dropped, they may make it another remedy ("Tuberculinum Residuum").
    def find_match(text)
      name = text.to_s.sub(AFTER_NAME, "")
      known = exact(name)
      return known if known

      words = words(name)
      completions = completions(words)
      BY_WORDS[words] || (completions.empty? ? closest(words) : (completions.first if completions.one?))
    end

    # Whether the text can only mean one remedy: its name, a known abbreviation, or
    # the start of a single name ("Lachesis", but not "Natrum").
    def identifies?(text)
      exact(text).present? || completions(words(text)).one?
    end

    # Names to suggest for something typed, best first: the name itself, the one it
    # stands for, names starting with it, names with a later word starting with
    # it, then close spellings. Shorter names win within a group.
    def search(query, limit: 10)
      typed = fold(query.to_s.squish)
      return [] if typed.empty?

      meant = find_match(query)
      completions = completions(words(query))
      word_count = typed.split.size
      ranked = FOLDED.filter_map do |folded, name|
        rank =
          if folded == typed then 0
          elsif name == meant then 1
          elsif folded.start_with?(typed) || completions.include?(name) then 2
          elsif folded.include?(" #{typed}") then 3
          elsif (distance = misspelling_distance(typed, folded.split.first(word_count).join(" "))) then 3 + distance
          end
        [ rank, name.length, name ] if rank
      end
      ranked.min(limit).map(&:last)
    end

    def levenshtein(s, t)
      m = s.length
      n = t.length
      return n if m.zero?
      return m if n.zero?

      d = Array.new(m + 1) { |i| i }
      (1..n).each do |j|
        prev = d[0]
        d[0] = j
        (1..m).each do |i|
          temp = d[i]
          d[i] = if s[i - 1] == t[j - 1]
            prev
          else
            [ prev + 1, d[i] + 1, d[i - 1] + 1 ].min
          end
          prev = temp
        end
      end
      d[m]
    end

    private

    # Labels write "Sulfur" and "Sulphur" for the same thing.
    def fold(text) = text.downcase.gsub("ph", "f")
    def key(text) = fold(text).gsub(/[[:space:]]+/, "")
    def words(text) = fold(text).split(/[[:space:].-]+/).reject(&:empty?)

    # The remedies with a spelling whose words start with the given ones, in order.
    def completions(words)
      return [] if words.sum(&:length) < 4 || words.any? { |word| word.length < 3 }

      BY_WORDS.filter_map do |spelling, name|
        name if spelling.size >= words.size && words.each_with_index.all? { |word, i| spelling[i].start_with?(word) }
      end.uniq
    end

    # The only remedy with the fewest misspelt words, at most one slip in each.
    # Short words alone are too close to each other to guess.
    def closest(words)
      return if words.all? { |word| word.length < 5 }

      slips = Hash.new { |hash, count| hash[count] = [] }
      BY_WORDS.each do |spelling, name|
        next unless spelling.size == words.size

        misspelt = spelling.zip(words).reject { |known, typed| known == typed }
        slips[misspelt.size] |= [ name ] if misspelt.all? { |known, typed| one_slip?(known, typed) }
      end
      nearest = slips.min&.last
      nearest.first if nearest&.one?
    end

    def one_slip?(known, typed)
      known.sub(LATIN_ENDING, "") == typed.sub(LATIN_ENDING, "") ||
        ((known.length - typed.length).abs <= 1 && levenshtein(known, typed) == 1)
    end

    # Edits between two spellings, nil when they are too different or too short to tell.
    def misspelling_distance(typed, name)
      return if typed.length < 5 || (name.length - typed.length).abs > 2

      distance = levenshtein(typed, name)
      distance if distance <= 2
    end
  end

  # Every spelling we know => the stored name.
  SPELLINGS = REMEDIES.each_with_object(RemedyNormalizer::ABBREVIATIONS.dup) do |name, spellings|
    spellings[name] = name
    case name
    when /\AKalium (.+)/ then spellings["Kali #{$1}"] = name
    when /\ANatrum (.+)/ then spellings["Natrium #{$1}"] = name
    when /\A(.+) Acidum\z/ then spellings["Acidum #{$1}"] = name
    end
  end.freeze

  BY_KEY = SPELLINGS.transform_keys { |spelling| key(spelling) }.freeze
  BY_WORDS = SPELLINGS.transform_keys { |spelling| words(spelling) }.freeze
  FOLDED = REMEDIES.to_h { |name| [ fold(name), name ] }.freeze
  private_constant :AFTER_NAME, :LATIN_ENDING, :SPELLINGS, :BY_KEY, :BY_WORDS, :FOLDED
end
