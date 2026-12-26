namespace Kubico.Api.Shopping;

/// <summary>
/// As listas-modelo prontas. As das compras trazem a secção do supermercado (as mesmas da lista de compras e das
/// receitas); as das malas não. As traduções ficam aqui, ao lado de cada texto: são só destas listas.
/// </summary>
public static class ReadyLists
{
    private const string Fresh = "Frutas e legumes";
    private const string Meat = "Carne e peixe";
    private const string Dairy = "Laticínios";
    private const string Pantry = "Mercearia";
    private const string Bakery = "Padaria";

    private static readonly (string Pt, string En, (string Pt, string En, string? Category)[] Items)[] All =
    [
        ("Mala para a praia", "Beach bag", [
            ("Protetor solar", "Sunscreen", null), ("Toalhas", "Towels", null), ("Fatos de banho", "Swimwear", null),
            ("Chapéus", "Hats", null), ("Óculos de sol", "Sunglasses", null), ("Chapéu de sol", "Beach umbrella", null),
            ("Água", "Water", null), ("Lanche", "Snacks", null), ("Muda de roupa", "Change of clothes", null),
            ("Brinquedos de praia", "Beach toys", null), ("Saco para o lixo", "Rubbish bag", null),
        ]),
        ("Fim de semana fora", "Weekend away", [
            ("Roupa para cada dia", "Clothes for each day", null), ("Roupa interior e meias", "Underwear and socks", null),
            ("Pijamas", "Pyjamas", null), ("Casaco", "Jacket", null), ("Escovas e pasta de dentes", "Toothbrushes and toothpaste", null),
            ("Champô e gel de banho", "Shampoo and shower gel", null), ("Medicamentos", "Medicines", null),
            ("Carregadores", "Chargers", null), ("Documentos", "Documents", null), ("Chaves de casa", "House keys", null),
            ("Livros e jogos", "Books and games", null),
        ]),
        ("Viagem com bebé", "Trip with a baby", [
            ("Fraldas", "Nappies", null), ("Toalhitas", "Wipes", null), ("Mudas de roupa", "Changes of clothes", null),
            ("Biberões e leite", "Bottles and milk", null), ("Babetes", "Bibs", null), ("Chupetas", "Dummies", null),
            ("Manta", "Blanket", null), ("Boneco preferido", "Favourite soft toy", null), ("Carrinho", "Pushchair", null),
            ("Creme da fralda", "Nappy cream", null), ("Termómetro", "Thermometer", null),
            ("Boletim de saúde", "Health booklet", null),
        ]),
        ("Regresso às aulas", "Back to school", [
            ("Mochila", "School bag", null), ("Estojo", "Pencil case", null), ("Cadernos", "Notebooks", null),
            ("Lápis e canetas", "Pencils and pens", null), ("Borracha e afia", "Rubber and sharpener", null),
            ("Lápis de cor", "Colouring pencils", null), ("Régua e esquadro", "Ruler and set square", null),
            ("Tesoura e cola", "Scissors and glue", null), ("Capas e separadores", "Folders and dividers", null),
            ("Manuais escolares", "School books", null), ("Etiquetas com o nome", "Name labels", null),
            ("Lancheira e garrafa", "Lunch box and bottle", null), ("Roupa de ginástica", "Sports kit", null),
        ]),
        ("Festa de anos", "Birthday party", [
            ("Bolo", "Cake", Bakery), ("Velas", "Candles", null), ("Balões", "Balloons", null), ("Convites", "Invitations", null),
            ("Pratos, copos e guardanapos", "Plates, cups and napkins", null), ("Sumos", "Juice", Pantry), ("Água", "Water", Pantry),
            ("Batatas fritas", "Crisps", Pantry), ("Pão para sandes", "Sandwich bread", Bakery), ("Fiambre e queijo", "Ham and cheese", Dairy),
            ("Fruta", "Fruit", Fresh), ("Lembranças", "Party bags", null),
        ]),
        ("Ceia de Natal", "Christmas dinner", [
            ("Bacalhau", "Salt cod", Meat), ("Peru", "Turkey", Meat), ("Batatas", "Potatoes", Fresh), ("Couves", "Cabbage", Fresh),
            ("Cenouras", "Carrots", Fresh), ("Alhos", "Garlic", Fresh), ("Ovos", "Eggs", Dairy), ("Manteiga", "Butter", Dairy),
            ("Azeite", "Olive oil", Pantry), ("Açúcar e canela", "Sugar and cinnamon", Pantry), ("Frutos secos", "Nuts and dried fruit", Pantry),
            ("Vinho e sumos", "Wine and juice", Pantry), ("Bolo-rei", "Bolo-rei (king cake)", Bakery),
            ("Pão para rabanadas", "Bread for French toast", Bakery), ("Papel de embrulho", "Wrapping paper", null),
        ]),
        ("Despensa básica", "Pantry basics", [
            ("Arroz", "Rice", Pantry), ("Massa", "Pasta", Pantry), ("Azeite", "Olive oil", Pantry), ("Sal", "Salt", Pantry),
            ("Açúcar", "Sugar", Pantry), ("Farinha", "Flour", Pantry), ("Polpa de tomate", "Tomato purée", Pantry),
            ("Feijão e grão", "Beans and chickpeas", Pantry), ("Atum", "Tuna", Pantry), ("Café", "Coffee", Pantry),
            ("Cebolas", "Onions", Fresh), ("Alhos", "Garlic", Fresh), ("Ovos", "Eggs", Dairy), ("Leite", "Milk", Dairy),
        ]),
        ("Caixa de primeiros socorros", "First aid kit", [
            ("Pensos rápidos", "Plasters", null), ("Compressas", "Gauze pads", null), ("Ligaduras", "Bandages", null),
            ("Adesivo", "Surgical tape", null), ("Desinfetante", "Antiseptic", null), ("Soro fisiológico", "Saline solution", null),
            ("Luvas descartáveis", "Disposable gloves", null), ("Tesoura e pinça", "Scissors and tweezers", null),
            ("Termómetro", "Thermometer", null), ("Saco de gelo", "Ice pack", null),
        ]),
    ];

    /// <summary>Os modelos prontos na língua pedida (as secções ficam em português, como nas listas).</summary>
    public static IReadOnlyList<ListTemplateDto> For(string language)
    {
        var english = language == "en";
        return [.. All.Select(l => new ListTemplateDto(
            null, english ? l.En : l.Pt, [.. l.Items.Select(i => new TemplateItemDto(english ? i.En : i.Pt, null, i.Category))]))];
    }
}
