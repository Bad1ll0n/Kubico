using Kubico.Domain;
using Kubico.Domain.Activity;
using Kubico.Domain.Calendar;
using Kubico.Domain.Expenses;
using Kubico.Domain.Chores;
using Kubico.Domain.Home;
using Kubico.Domain.Households;
using Kubico.Domain.Meals;
using Kubico.Domain.Notifications;
using Kubico.Domain.Payments;
using Kubico.Domain.Rewards;
using Kubico.Domain.Shopping;
using Kubico.Domain.Support;
using Kubico.Domain.Users;
using Microsoft.AspNetCore.DataProtection.EntityFrameworkCore;
using Microsoft.EntityFrameworkCore;
using Microsoft.EntityFrameworkCore.Storage.ValueConversion;

namespace Kubico.Infrastructure.Persistence;

public class KubicoDbContext(DbContextOptions<KubicoDbContext> options) : DbContext(options), IDataProtectionKeyContext
{
    public DbSet<User> Users => Set<User>();
    public DbSet<RefreshToken> RefreshTokens => Set<RefreshToken>();
    public DbSet<PasswordReset> PasswordResets => Set<PasswordReset>();
    public DbSet<Household> Households => Set<Household>();
    public DbSet<Membership> Memberships => Set<Membership>();
    public DbSet<Invite> Invites => Set<Invite>();
    public DbSet<ShoppingList> ShoppingLists => Set<ShoppingList>();
    public DbSet<ShoppingItem> ShoppingItems => Set<ShoppingItem>();
    public DbSet<PurchaseRecord> PurchaseRecords => Set<PurchaseRecord>();
    public DbSet<RecurringItem> RecurringItems => Set<RecurringItem>();
    public DbSet<Recipe> Recipes => Set<Recipe>();
    public DbSet<MealPlanEntry> MealPlan => Set<MealPlanEntry>();
    public DbSet<Expense> Expenses => Set<Expense>();
    public DbSet<Settlement> Settlements => Set<Settlement>();
    public DbSet<RecurringPayment> RecurringPayments => Set<RecurringPayment>();
    public DbSet<PaymentOccurrence> PaymentOccurrences => Set<PaymentOccurrence>();
    public DbSet<Appliance> Appliances => Set<Appliance>();
    public DbSet<HomeDocument> HomeDocuments => Set<HomeDocument>();
    public DbSet<HomeFile> HomeFiles => Set<HomeFile>();
    public DbSet<HouseNote> HouseNotes => Set<HouseNote>();
    public DbSet<HouseContact> HouseContacts => Set<HouseContact>();
    public DbSet<SmartHomeConnection> SmartHomeConnections => Set<SmartHomeConnection>();
    public DbSet<SmartHomeRule> SmartHomeRules => Set<SmartHomeRule>();
    public DbSet<ChorePhoto> ChorePhotos => Set<ChorePhoto>();
    public DbSet<ActivityEntry> ActivityEntries => Set<ActivityEntry>();
    public DbSet<Allowance> Allowances => Set<Allowance>();
    public DbSet<AllowancePayment> AllowancePayments => Set<AllowancePayment>();
    public DbSet<ProductInfo> ProductInfos => Set<ProductInfo>();
    public DbSet<HouseholdProduct> HouseholdProducts => Set<HouseholdProduct>();
    public DbSet<Chore> Chores => Set<Chore>();
    public DbSet<ChoreCompletion> ChoreCompletions => Set<ChoreCompletion>();
    public DbSet<CalendarEvent> CalendarEvents => Set<CalendarEvent>();
    public DbSet<EventReminder> EventReminders => Set<EventReminder>();
    public DbSet<Reward> Rewards => Set<Reward>();
    public DbSet<RewardRedemption> RewardRedemptions => Set<RewardRedemption>();
    public DbSet<Notification> Notifications => Set<Notification>();
    public DbSet<NotificationPreferences> NotificationPreferences => Set<NotificationPreferences>();
    public DbSet<SentReminder> SentReminders => Set<SentReminder>();
    public DbSet<UserPhoto> UserPhotos => Set<UserPhoto>();
    public DbSet<CheckIn> CheckIns => Set<CheckIn>();
    public DbSet<Kubico.Domain.Budget.BudgetLimit> BudgetLimits => Set<Kubico.Domain.Budget.BudgetLimit>();
    public DbSet<Kubico.Domain.Budget.BudgetAlert> BudgetAlerts => Set<Kubico.Domain.Budget.BudgetAlert>();
    public DbSet<Kubico.Domain.Budget.SavingsGoal> SavingsGoals => Set<Kubico.Domain.Budget.SavingsGoal>();
    public DbSet<Kubico.Domain.Budget.SavingsMovement> SavingsMovements => Set<Kubico.Domain.Budget.SavingsMovement>();
    public DbSet<Kubico.Domain.Health.HealthProfile> HealthProfiles => Set<Kubico.Domain.Health.HealthProfile>();
    public DbSet<Kubico.Domain.Health.Medication> Medications => Set<Kubico.Domain.Health.Medication>();
    public DbSet<Kubico.Domain.Health.MedicationDose> MedicationDoses => Set<Kubico.Domain.Health.MedicationDose>();
    public DbSet<ListTemplate> ListTemplates => Set<ListTemplate>();
    public DbSet<Kubico.Domain.Meals.PantryItem> PantryItems => Set<Kubico.Domain.Meals.PantryItem>();
    public DbSet<Kubico.Domain.Meters.Meter> Meters => Set<Kubico.Domain.Meters.Meter>();
    public DbSet<Kubico.Domain.Meters.MeterReading> MeterReadings => Set<Kubico.Domain.Meters.MeterReading>();
    public DbSet<Kubico.Domain.Pets.Pet> Pets => Set<Kubico.Domain.Pets.Pet>();
    public DbSet<Kubico.Domain.Pets.PetCare> PetCares => Set<Kubico.Domain.Pets.PetCare>();
    public DbSet<Kubico.Domain.Pets.PetRecord> PetRecords => Set<Kubico.Domain.Pets.PetRecord>();
    public DbSet<Kubico.Domain.Pets.PetMeal> PetMeals => Set<Kubico.Domain.Pets.PetMeal>();
    public DbSet<Kubico.Domain.Polls.Poll> Polls => Set<Kubico.Domain.Polls.Poll>();
    public DbSet<Kubico.Domain.Polls.PollVote> PollVotes => Set<Kubico.Domain.Polls.PollVote>();
    public DbSet<Kubico.Domain.Care.CareStay> CareStays => Set<Kubico.Domain.Care.CareStay>();
    public DbSet<Kubico.Domain.Care.CareInfo> CareInfos => Set<Kubico.Domain.Care.CareInfo>();
    public DbSet<OutsideCalendar> OutsideCalendars => Set<OutsideCalendar>();
    public DbSet<OutsideEvent> OutsideEvents => Set<OutsideEvent>();
    public DbSet<Kubico.Domain.Planning.Responsibility> Responsibilities => Set<Kubico.Domain.Planning.Responsibility>();
    public DbSet<Kubico.Domain.Planning.WeeklyMeeting> WeeklyMeetings => Set<Kubico.Domain.Planning.WeeklyMeeting>();
    public DbSet<Kubico.Domain.School.SchoolCard> SchoolCards => Set<Kubico.Domain.School.SchoolCard>();
    public DbSet<Kubico.Domain.School.SchoolLesson> SchoolLessons => Set<Kubico.Domain.School.SchoolLesson>();
    public DbSet<Kubico.Domain.School.SchoolWork> SchoolWorks => Set<Kubico.Domain.School.SchoolWork>();
    public DbSet<Kubico.Domain.Wall.WallPost> WallPosts => Set<Kubico.Domain.Wall.WallPost>();
    public DbSet<Kubico.Domain.Wall.WallPhoto> WallPhotos => Set<Kubico.Domain.Wall.WallPhoto>();
    public DbSet<Kubico.Domain.Wall.WallReaction> WallReactions => Set<Kubico.Domain.Wall.WallReaction>();
    public DbSet<Kubico.Domain.Assistant.AssistantUsage> AssistantUsages => Set<Kubico.Domain.Assistant.AssistantUsage>();
    public DbSet<Kubico.Domain.Assistant.AssistantBudget> AssistantBudgets => Set<Kubico.Domain.Assistant.AssistantBudget>();
    public DbSet<PushDevice> PushDevices => Set<PushDevice>();
    public DbSet<MemberAbsence> MemberAbsences => Set<MemberAbsence>();
    public DbSet<HouseholdPermission> HouseholdPermissions => Set<HouseholdPermission>();
    public DbSet<Feedback> Feedback => Set<Feedback>();
    public DbSet<CalendarConnection> CalendarConnections => Set<CalendarConnection>();
    public DbSet<CalendarEventLink> CalendarEventLinks => Set<CalendarEventLink>();

    /// <summary>As chaves que cifram os tokens das contas ligadas (têm de sobreviver a reinícios e a novas versões).</summary>
    public DbSet<DataProtectionKey> DataProtectionKeys => Set<DataProtectionKey>();

    /// <summary>
    /// Antes de gravar, as entidades com concorrência otimista (<see cref="IVersioned"/>) que mudaram ganham uma
    /// versão nova; o UPDATE leva a antiga no WHERE e falha (DbUpdateConcurrencyException) se outro pedido gravou
    /// entretanto. Serve igual em SQLite e PostgreSQL.
    /// </summary>
    public override int SaveChanges(bool acceptAllChangesOnSuccess)
    {
        RenewVersions();
        UpdateRecurrenceEnds();
        return base.SaveChanges(acceptAllChangesOnSuccess);
    }

    public override Task<int> SaveChangesAsync(bool acceptAllChangesOnSuccess, CancellationToken cancellationToken = default)
    {
        RenewVersions();
        UpdateRecurrenceEnds();
        return base.SaveChangesAsync(acceptAllChangesOnSuccess, cancellationToken);
    }

    /// <summary>
    /// Os eventos novos ou alterados recalculam <see cref="CalendarEvent.RecurrenceEndDate"/> (o fim da série), seja
    /// qual for o caminho que mudou a repetição ou as datas (endpoints, sincronização, desfazer).
    /// </summary>
    private void UpdateRecurrenceEnds()
    {
        foreach (var entry in ChangeTracker.Entries<CalendarEvent>())
        {
            if (entry.State is EntityState.Added or EntityState.Modified)
            {
                entry.Entity.UpdateRecurrenceEnd();
            }
        }
    }

    /// <summary>
    /// Marca a entidade como alterada (ganha uma versão nova ao gravar), sem mudar mais nada: um "cadeado" para
    /// operações que leem várias linhas e depois inserem outra (por exemplo, ver o saldo e pedir uma recompensa).
    /// </summary>
    public void Touch(IVersioned entity) => Entry(entity).Property(nameof(IVersioned.Version)).IsModified = true;

    private void RenewVersions()
    {
        foreach (var entry in ChangeTracker.Entries<IVersioned>())
        {
            if (entry.State == EntityState.Modified)
            {
                entry.Entity.Version = Guid.NewGuid();
            }
            else if (entry.State == EntityState.Added && entry.Entity.Version == Guid.Empty)
            {
                entry.Entity.Version = Guid.NewGuid();
            }
        }
    }

    protected override void ConfigureConventions(ModelConfigurationBuilder configurationBuilder)
    {
        // SQLite (usado nos testes) não ordena nem compara DateTimeOffset; guardamos como número.
        if (Database.IsSqlite())
        {
            configurationBuilder.Properties<DateTimeOffset>().HaveConversion<DateTimeOffsetToBinaryConverter>();
        }
    }

    protected override void OnModelCreating(ModelBuilder modelBuilder)
    {
        modelBuilder.Entity<User>(e =>
        {
            e.Property(u => u.Email).HasMaxLength(256);
            e.Property(u => u.DisplayName).HasMaxLength(100);
            e.Property(u => u.PinHash).HasMaxLength(200);
            e.Property(u => u.Language).HasMaxLength(8).HasDefaultValue(User.DefaultLanguage);
            e.HasIndex(u => u.Email).IsUnique();

            // Os perfis de criança são da casa: apagar a casa apaga-os.
            e.HasOne<Household>().WithMany().HasForeignKey(u => u.ManagedByHouseholdId).OnDelete(DeleteBehavior.Cascade);
        });

        modelBuilder.Entity<PasswordReset>(e =>
        {
            e.Property(r => r.CodeHash).HasMaxLength(64);
            e.HasIndex(r => new { r.UserId, r.CreatedAt });
            e.HasIndex(r => r.ExpiresAt);
            e.HasOne(r => r.User).WithMany().HasForeignKey(r => r.UserId).OnDelete(DeleteBehavior.Cascade);
        });

        modelBuilder.Entity<RefreshToken>(e =>
        {
            e.Property(t => t.TokenHash).HasMaxLength(64);
            e.Property(t => t.Device).HasMaxLength(200);
            e.HasIndex(t => t.TokenHash).IsUnique();
            e.HasIndex(t => t.FamilyId);
            e.HasIndex(t => t.UserId);
            e.HasIndex(t => t.ExpiresAt);
            e.HasOne(t => t.User).WithMany().HasForeignKey(t => t.UserId).OnDelete(DeleteBehavior.Cascade);
        });

        modelBuilder.Entity<Household>(e =>
        {
            e.Property(h => h.Name).HasMaxLength(100);
            e.Property(h => h.TimeZoneId).HasMaxLength(64).HasDefaultValue(Household.DefaultTimeZoneId);
            e.Property(h => h.ChildSignInCode).HasMaxLength(16);
            e.HasIndex(h => h.ChildSignInCode).IsUnique();
            e.Property(h => h.MeetingDay).HasConversion<string>().HasMaxLength(10);
        });

        modelBuilder.Entity<Membership>(e =>
        {
            e.Property(m => m.Role).HasConversion<string>().HasMaxLength(20);
            e.Property(m => m.Color).HasMaxLength(7);
            e.Property(m => m.CalendarFeedToken).HasMaxLength(64);
            e.HasIndex(m => new { m.HouseholdId, m.UserId }).IsUnique();
            e.HasIndex(m => m.CalendarFeedToken).IsUnique();
            e.HasIndex(m => m.AccessUntil);
            e.HasOne(m => m.Household).WithMany(h => h.Members).HasForeignKey(m => m.HouseholdId).OnDelete(DeleteBehavior.Cascade);
            e.HasOne(m => m.User).WithMany(u => u.Memberships).HasForeignKey(m => m.UserId).OnDelete(DeleteBehavior.Cascade);
        });

        modelBuilder.Entity<Invite>(e =>
        {
            e.Property(i => i.Code).HasMaxLength(16);
            e.Property(i => i.Role).HasConversion<string>().HasMaxLength(20);
            e.Property(i => i.UsedCount).HasDefaultValue(0);
            e.HasIndex(i => i.Code).IsUnique();
            e.HasOne<Kubico.Domain.Care.CareStay>().WithMany().HasForeignKey(i => i.StayId).OnDelete(DeleteBehavior.Cascade);
            e.HasOne(i => i.Household).WithMany(h => h.Invites).HasForeignKey(i => i.HouseholdId).OnDelete(DeleteBehavior.Cascade);
        });

        modelBuilder.Entity<ShoppingList>(e =>
        {
            e.Property(l => l.Name).HasMaxLength(100);
            e.HasIndex(l => l.HouseholdId);
            e.HasOne(l => l.Household).WithMany().HasForeignKey(l => l.HouseholdId).OnDelete(DeleteBehavior.Cascade);
        });

        modelBuilder.Entity<ListTemplate>(e =>
        {
            e.Property(t => t.Name).HasMaxLength(ListTemplate.MaxName);
            e.HasIndex(t => t.HouseholdId);
            e.OwnsMany(t => t.Items, i => i.ToJson());
            e.HasOne<Household>().WithMany().HasForeignKey(t => t.HouseholdId).OnDelete(DeleteBehavior.Cascade);
        });

        modelBuilder.Entity<ShoppingItem>(e =>
        {
            e.Property(i => i.Name).HasMaxLength(200);
            e.Property(i => i.Quantity).HasMaxLength(50);
            e.Property(i => i.Category).HasMaxLength(50);
            e.Property(i => i.Barcode).HasMaxLength(14);
            e.HasIndex(i => i.ListId);

            // A exportação RGPD procura o que cada pessoa pôs nas listas (P15).
            e.HasIndex(i => i.AddedByUserId);
            e.HasOne(i => i.List).WithMany(l => l.Items).HasForeignKey(i => i.ListId).OnDelete(DeleteBehavior.Cascade);
        });

        modelBuilder.Entity<PurchaseRecord>(e =>
        {
            e.HasKey(p => p.ItemId);
            e.Property(p => p.Name).HasMaxLength(200);
            e.Property(p => p.NameKey).HasMaxLength(200);
            e.Property(p => p.Category).HasMaxLength(50);
            e.HasIndex(p => new { p.ListId, p.PurchasedAt });
            e.HasIndex(p => p.UserId);
            e.HasIndex(p => p.PurchasedAt);
            e.HasOne<ShoppingList>().WithMany().HasForeignKey(p => p.ListId).OnDelete(DeleteBehavior.Cascade);
        });

        modelBuilder.Entity<Recipe>(e =>
        {
            e.Property(r => r.Title).HasMaxLength(200);
            e.Property(r => r.Notes).HasMaxLength(2000);
            e.HasIndex(r => r.HouseholdId);
            e.OwnsMany(r => r.Ingredients, i => i.ToJson());
            e.HasOne<Household>().WithMany().HasForeignKey(r => r.HouseholdId).OnDelete(DeleteBehavior.Cascade);
        });

        modelBuilder.Entity<Appliance>(e =>
        {
            e.Property(x => x.Name).HasMaxLength(200);
            e.Property(x => x.Kind).HasConversion<string>().HasMaxLength(20);
            e.Property(x => x.Room).HasMaxLength(100);
            e.Property(x => x.Brand).HasMaxLength(100);
            e.Property(x => x.Model).HasMaxLength(100);
            e.Property(x => x.Plate).HasMaxLength(20);
            e.Property(x => x.Notes).HasMaxLength(2000);
            e.HasIndex(x => x.HouseholdId);
            e.OwnsMany(x => x.Maintenance, m => m.ToJson());
            e.HasOne<Household>().WithMany().HasForeignKey(x => x.HouseholdId).OnDelete(DeleteBehavior.Cascade);
        });

        modelBuilder.Entity<HomeDocument>(e =>
        {
            e.Property(x => x.Name).HasMaxLength(200);
            e.Property(x => x.Kind).HasConversion<string>().HasMaxLength(20);
            e.HasIndex(x => x.HouseholdId);
            e.HasIndex(x => x.OwnerUserId);
            e.HasOne<Household>().WithMany().HasForeignKey(x => x.HouseholdId).OnDelete(DeleteBehavior.Cascade);
        });

        modelBuilder.Entity<HomeFile>(e =>
        {
            e.Property(x => x.FileName).HasMaxLength(200);
            e.Property(x => x.ContentType).HasMaxLength(50);
            e.HasIndex(x => x.OwnerId);
            e.HasIndex(x => x.HouseholdId);
            e.HasOne<Household>().WithMany().HasForeignKey(x => x.HouseholdId).OnDelete(DeleteBehavior.Cascade);
        });

        modelBuilder.Entity<HouseNote>(e =>
        {
            e.Property(x => x.Text).HasMaxLength(500);
            e.HasIndex(x => x.HouseholdId);
            e.HasOne<Household>().WithMany().HasForeignKey(x => x.HouseholdId).OnDelete(DeleteBehavior.Cascade);
        });

        modelBuilder.Entity<SmartHomeConnection>(e =>
        {
            e.HasKey(x => x.HouseholdId);
            e.Property(x => x.BaseUrl).HasMaxLength(300);
            e.Property(x => x.LastError).HasMaxLength(300);
            e.HasOne<Household>().WithOne().HasForeignKey<SmartHomeConnection>(x => x.HouseholdId).OnDelete(DeleteBehavior.Cascade);
        });

        modelBuilder.Entity<SmartHomeRule>(e =>
        {
            e.Property(x => x.EntityId).HasMaxLength(255);
            e.Property(x => x.EntityName).HasMaxLength(200);
            e.Property(x => x.ToState).HasMaxLength(100);
            e.Property(x => x.ChoreTitle).HasMaxLength(200);
            e.Property(x => x.LastState).HasMaxLength(255);
            e.HasIndex(x => x.HouseholdId);
            e.HasOne<Household>().WithMany().HasForeignKey(x => x.HouseholdId).OnDelete(DeleteBehavior.Cascade);
        });

        modelBuilder.Entity<HouseContact>(e =>
        {
            e.Property(x => x.Name).HasMaxLength(200);
            e.Property(x => x.Role).HasMaxLength(100);
            e.Property(x => x.Phone).HasMaxLength(40);
            e.Property(x => x.Notes).HasMaxLength(1000);
            e.HasIndex(x => x.HouseholdId);
            e.HasOne<Household>().WithMany().HasForeignKey(x => x.HouseholdId).OnDelete(DeleteBehavior.Cascade);
        });

        modelBuilder.Entity<Expense>(e =>
        {
            e.Property(x => x.Description).HasMaxLength(200);
            e.Property(x => x.Category).HasMaxLength(50);
            e.HasIndex(x => new { x.HouseholdId, x.Date });
            e.HasIndex(x => x.PaidByUserId);
            e.OwnsMany(x => x.Shares, sh => sh.ToJson());
            e.HasOne<Household>().WithMany().HasForeignKey(x => x.HouseholdId).OnDelete(DeleteBehavior.Cascade);
        });

        modelBuilder.Entity<Settlement>(e =>
        {
            e.HasIndex(x => new { x.HouseholdId, x.Date });
            e.HasIndex(x => x.FromUserId);
            e.HasOne<Household>().WithMany().HasForeignKey(x => x.HouseholdId).OnDelete(DeleteBehavior.Cascade);
        });

        modelBuilder.Entity<RecurringPayment>(e =>
        {
            e.Property(x => x.Name).HasMaxLength(100);
            e.Property(x => x.Notes).HasMaxLength(1000);
            e.Property(x => x.Category).HasConversion<string>().HasMaxLength(20);
            e.Property(x => x.Method).HasConversion<string>().HasMaxLength(20);
            e.Property(x => x.Unit).HasConversion<string>().HasMaxLength(10);
            e.Property(x => x.Rule).HasConversion<string>().HasMaxLength(20);
            e.HasIndex(x => x.HouseholdId);
            e.HasIndex(x => x.OwnerUserId);
            e.HasOne<Household>().WithMany().HasForeignKey(x => x.HouseholdId).OnDelete(DeleteBehavior.Cascade);
        });

        modelBuilder.Entity<PaymentOccurrence>(e =>
        {
            e.Property(x => x.Status).HasConversion<string>().HasMaxLength(10);
            // Um vencimento só se paga uma vez, e uma despesa só vem de um pagamento.
            e.HasIndex(x => new { x.PaymentId, x.DueDate }).IsUnique();
            e.HasIndex(x => x.ExpenseId).IsUnique();
            e.HasIndex(x => x.PaidByUserId);
            e.HasIndex(x => x.HouseholdId);
            e.HasOne<RecurringPayment>().WithMany().HasForeignKey(x => x.PaymentId).OnDelete(DeleteBehavior.Cascade);
        });

        modelBuilder.Entity<MealPlanEntry>(e =>
        {
            e.Property(m => m.Slot).HasConversion<string>().HasMaxLength(10);
            e.Property(m => m.Text).HasMaxLength(200);
            e.HasIndex(m => new { m.HouseholdId, m.Date, m.Slot }).IsUnique();
            e.HasOne<Household>().WithMany().HasForeignKey(m => m.HouseholdId).OnDelete(DeleteBehavior.Cascade);

            // Apagar uma receita tira-a do plano (o dia fica vazio).
            e.HasOne<Recipe>().WithMany().HasForeignKey(m => m.RecipeId).OnDelete(DeleteBehavior.SetNull);
        });

        modelBuilder.Entity<RecurringItem>(e =>
        {
            e.Property(r => r.Name).HasMaxLength(200);
            e.Property(r => r.Quantity).HasMaxLength(50);
            e.Property(r => r.Category).HasMaxLength(50);
            e.HasIndex(r => r.NextDate);
            e.HasOne<ShoppingList>().WithMany().HasForeignKey(r => r.ListId).OnDelete(DeleteBehavior.Cascade);
        });

        modelBuilder.Entity<Allowance>(e =>
        {
            e.HasKey(a => new { a.HouseholdId, a.UserId });
            e.HasIndex(a => a.UserId);
            e.Property(a => a.Period).HasConversion<string>().HasMaxLength(20);
            e.HasOne<Household>().WithMany().HasForeignKey(a => a.HouseholdId).OnDelete(DeleteBehavior.Cascade);
        });

        modelBuilder.Entity<AllowancePayment>(e =>
        {
            e.Property(p => p.BonusPerChoreCents).HasDefaultValue(0);
            e.HasIndex(p => new { p.HouseholdId, p.UserId, p.PeriodStart }).IsUnique();
            e.HasIndex(p => p.UserId);
            e.HasOne<Household>().WithMany().HasForeignKey(p => p.HouseholdId).OnDelete(DeleteBehavior.Cascade);
        });

        modelBuilder.Entity<ActivityEntry>(e =>
        {
            e.HasKey(a => a.Id);
            e.Property(a => a.Id).ValueGeneratedOnAdd();
            e.Property(a => a.Module).HasConversion<string>().HasMaxLength(20);
            e.Property(a => a.RequiredAccess).HasConversion<string>().HasMaxLength(20);
            e.Property(a => a.Summary).HasMaxLength(300);
            e.HasIndex(a => new { a.HouseholdId, a.Id });
            e.HasIndex(a => a.CreatedAt);
            e.HasOne<Household>().WithMany().HasForeignKey(a => a.HouseholdId).OnDelete(DeleteBehavior.Cascade);
        });

        modelBuilder.Entity<ChorePhoto>(e =>
        {
            e.Property(p => p.ContentType).HasMaxLength(50);
            e.HasIndex(p => p.HouseholdId);
            e.HasOne<Household>().WithMany().HasForeignKey(p => p.HouseholdId).OnDelete(DeleteBehavior.Cascade);
        });

        modelBuilder.Entity<ProductInfo>(e =>
        {
            e.HasKey(p => p.Barcode);
            e.Property(p => p.Barcode).HasMaxLength(14);
            e.Property(p => p.Name).HasMaxLength(200);
            e.Property(p => p.Brand).HasMaxLength(100);
            e.Property(p => p.Size).HasMaxLength(50);
            e.Property(p => p.Category).HasMaxLength(50);
        });

        modelBuilder.Entity<HouseholdProduct>(e =>
        {
            e.HasKey(p => new { p.HouseholdId, p.Barcode });
            e.Property(p => p.Barcode).HasMaxLength(14);
            e.Property(p => p.Name).HasMaxLength(200);
            e.Property(p => p.Category).HasMaxLength(50);
            e.HasOne<Household>().WithMany().HasForeignKey(p => p.HouseholdId).OnDelete(DeleteBehavior.Cascade);
        });

        modelBuilder.Entity<Chore>(e =>
        {
            e.Property(c => c.Title).HasMaxLength(200);
            e.Property(c => c.Notes).HasMaxLength(1000);
            e.Property(c => c.Recurrence).HasConversion<string>().HasMaxLength(20);
            e.Property(c => c.TimeOfDay).HasConversion<string>().HasMaxLength(20);
            e.HasIndex(c => new { c.HouseholdId, c.DueDate });
            e.HasOne(c => c.Household).WithMany().HasForeignKey(c => c.HouseholdId).OnDelete(DeleteBehavior.Cascade);
        });

        modelBuilder.Entity<ChoreCompletion>(e =>
        {
            e.HasIndex(c => new { c.ChoreId, c.CompletedAt });
            e.HasIndex(c => c.UserId);
            e.HasIndex(c => c.PhotoId);
            e.HasOne<ChorePhoto>().WithMany().HasForeignKey(c => c.PhotoId).OnDelete(DeleteBehavior.SetNull);
            e.HasOne(c => c.Chore).WithMany(c => c.Completions).HasForeignKey(c => c.ChoreId).OnDelete(DeleteBehavior.Cascade);
        });

        modelBuilder.Entity<CalendarEvent>(e =>
        {
            e.Property(c => c.Title).HasMaxLength(200);
            e.Property(c => c.Notes).HasMaxLength(1000);
            e.Property(c => c.Location).HasMaxLength(200);
            e.Property(c => c.Recurrence).HasMaxLength(200);
            e.HasIndex(c => new { c.HouseholdId, c.StartsAt });
            e.HasIndex(c => new { c.HouseholdId, c.StartDate });
            e.HasIndex(c => new { c.SeriesId, c.OriginalDate });

            // Um evento que não é da casa tem sempre dono (senão ninguém o via), e um da casa nunca.
            e.Property(c => c.Visibility).HasConversion<string>().HasMaxLength(20);
            e.HasIndex(c => c.OwnerUserId);
            e.HasOne<User>().WithMany().HasForeignKey(c => c.OwnerUserId).OnDelete(DeleteBehavior.Cascade);
            e.ToTable(t => t.HasCheckConstraint(
                "CK_CalendarEvents_Owner", "(\"Visibility\" = 'Household') = (\"OwnerUserId\" IS NULL)"));
            e.HasIndex(c => c.CreatedByUserId);
            e.HasOne(c => c.Household).WithMany().HasForeignKey(c => c.HouseholdId).OnDelete(DeleteBehavior.Cascade);

            // Apagar uma série apaga as suas exceções.
            e.HasOne<CalendarEvent>().WithMany().HasForeignKey(c => c.SeriesId).OnDelete(DeleteBehavior.Cascade);
        });

        modelBuilder.Entity<EventReminder>(e =>
        {
            e.HasKey(r => new { r.EventId, r.UserId });
            e.HasIndex(r => new { r.UserId, r.HouseholdId });
            e.HasOne<CalendarEvent>().WithMany().HasForeignKey(r => r.EventId).OnDelete(DeleteBehavior.Cascade);
            e.HasOne<User>().WithMany().HasForeignKey(r => r.UserId).OnDelete(DeleteBehavior.Cascade);
        });

        modelBuilder.Entity<Reward>(e =>
        {
            e.Property(r => r.Title).HasMaxLength(100);
            e.Property(r => r.Description).HasMaxLength(500);
            e.HasIndex(r => r.HouseholdId);
            e.HasOne(r => r.Household).WithMany().HasForeignKey(r => r.HouseholdId).OnDelete(DeleteBehavior.Cascade);
        });

        modelBuilder.Entity<RewardRedemption>(e =>
        {
            e.Property(r => r.RewardTitle).HasMaxLength(100);
            e.Property(r => r.Status).HasConversion<string>().HasMaxLength(20);
            e.HasIndex(r => new { r.HouseholdId, r.RequestedAt });
            e.HasIndex(r => new { r.HouseholdId, r.UserId });
            e.HasIndex(r => r.UserId);
            e.HasOne<Household>().WithMany().HasForeignKey(r => r.HouseholdId).OnDelete(DeleteBehavior.Cascade);

            // O histórico fica, mesmo que a recompensa seja apagada.
            e.HasOne<Reward>().WithMany().HasForeignKey(r => r.RewardId).OnDelete(DeleteBehavior.SetNull);
        });

        modelBuilder.Entity<Notification>(e =>
        {
            e.Property(n => n.Title).HasMaxLength(200);
            e.Property(n => n.Body).HasMaxLength(500);
            e.Property(n => n.PushTitle).HasMaxLength(200);
            e.Property(n => n.PushBody).HasMaxLength(500);
            e.Property(n => n.Kind).HasConversion<string>().HasMaxLength(30);
            e.HasIndex(n => new { n.UserId, n.CreatedAt });

            // Só os avisos por enviar (poucos), que o envio procura a cada minuto; e a limpeza dos antigos.
            e.HasIndex(n => n.UserId).HasFilter("\"PushedAt\" IS NULL").HasDatabaseName("IX_Notifications_Pending");
            e.HasIndex(n => n.CreatedAt);
            e.HasOne<User>().WithMany().HasForeignKey(n => n.UserId).OnDelete(DeleteBehavior.Cascade);
            e.HasOne<Household>().WithMany().HasForeignKey(n => n.HouseholdId).OnDelete(DeleteBehavior.Cascade);
        });

        modelBuilder.Entity<Kubico.Domain.Assistant.AssistantUsage>(e =>
        {
            e.HasKey(u => new { u.HouseholdId, u.Day });
            e.HasOne<Household>().WithMany().HasForeignKey(u => u.HouseholdId).OnDelete(DeleteBehavior.Cascade);
        });

        modelBuilder.Entity<Kubico.Domain.Assistant.AssistantBudget>(e =>
        {
            e.HasKey(b => new { b.Scope, b.Day });
            e.Property(b => b.Scope).HasMaxLength(50);
        });

        modelBuilder.Entity<Kubico.Domain.Budget.BudgetLimit>(e =>
        {
            e.HasKey(x => new { x.HouseholdId, x.Category });
            e.Property(x => x.Category).HasConversion<string>().HasMaxLength(20);
            e.HasOne<Household>().WithMany().HasForeignKey(x => x.HouseholdId).OnDelete(DeleteBehavior.Cascade);
        });

        modelBuilder.Entity<Kubico.Domain.Budget.BudgetAlert>(e =>
        {
            e.HasKey(x => new { x.HouseholdId, x.Category, x.Month, x.Percent });
            e.Property(x => x.Category).HasConversion<string>().HasMaxLength(20);
            e.HasOne<Household>().WithMany().HasForeignKey(x => x.HouseholdId).OnDelete(DeleteBehavior.Cascade);
        });

        modelBuilder.Entity<Kubico.Domain.Budget.SavingsGoal>(e =>
        {
            e.Property(x => x.Name).HasMaxLength(Kubico.Domain.Budget.SavingsGoal.MaxName);
            e.HasIndex(x => x.HouseholdId);
            e.HasOne<Household>().WithMany().HasForeignKey(x => x.HouseholdId).OnDelete(DeleteBehavior.Cascade);
            e.HasOne<User>().WithMany().HasForeignKey(x => x.OwnerUserId).OnDelete(DeleteBehavior.Cascade);
        });

        modelBuilder.Entity<Kubico.Domain.Budget.SavingsMovement>(e =>
        {
            e.Property(x => x.Note).HasMaxLength(Kubico.Domain.Budget.SavingsMovement.MaxNote);
            e.HasIndex(x => x.GoalId);
            e.HasOne<Kubico.Domain.Budget.SavingsGoal>().WithMany().HasForeignKey(x => x.GoalId).OnDelete(DeleteBehavior.Cascade);
        });

        modelBuilder.Entity<Kubico.Domain.Health.HealthProfile>(e =>
        {
            e.HasKey(x => new { x.HouseholdId, x.UserId });
            e.HasOne<Household>().WithMany().HasForeignKey(x => x.HouseholdId).OnDelete(DeleteBehavior.Cascade);
            e.HasOne<User>().WithMany().HasForeignKey(x => x.UserId).OnDelete(DeleteBehavior.Cascade);
        });

        modelBuilder.Entity<Kubico.Domain.Health.Medication>(e =>
        {
            e.Property(x => x.Name).HasMaxLength(Kubico.Domain.Health.Medication.MaxName);
            e.Property(x => x.Dose).HasMaxLength(Kubico.Domain.Health.Medication.MaxDose);
            e.Property(x => x.Notes).HasMaxLength(Kubico.Domain.Health.Medication.MaxNotes);
            e.Property(x => x.Times).HasMaxLength(60);
            e.Ignore(x => x.TimesOfDay);
            e.HasIndex(x => new { x.HouseholdId, x.UserId });
            e.HasOne<Household>().WithMany().HasForeignKey(x => x.HouseholdId).OnDelete(DeleteBehavior.Cascade);
            e.HasOne<User>().WithMany().HasForeignKey(x => x.UserId).OnDelete(DeleteBehavior.Cascade);
        });

        modelBuilder.Entity<Kubico.Domain.Health.MedicationDose>(e =>
        {
            e.HasKey(x => new { x.MedicationId, x.Date, x.Time });
            e.HasOne<Kubico.Domain.Health.Medication>().WithMany().HasForeignKey(x => x.MedicationId).OnDelete(DeleteBehavior.Cascade);
        });

        modelBuilder.Entity<Kubico.Domain.Pets.Pet>(e =>
        {
            e.Property(x => x.Name).HasMaxLength(Kubico.Domain.Pets.Pet.MaxName);
            e.Property(x => x.Species).HasConversion<string>().HasMaxLength(20);
            e.Property(x => x.Breed).HasMaxLength(80);
            e.Property(x => x.Chip).HasMaxLength(40);
            e.Property(x => x.VetName).HasMaxLength(100);
            e.Property(x => x.VetPhone).HasMaxLength(40);
            e.Property(x => x.Food).HasMaxLength(200);
            e.Property(x => x.Notes).HasMaxLength(1000);
            e.HasIndex(x => x.HouseholdId);
            e.HasOne<Household>().WithMany().HasForeignKey(x => x.HouseholdId).OnDelete(DeleteBehavior.Cascade);
        });

        modelBuilder.Entity<Kubico.Domain.Pets.PetCare>(e =>
        {
            e.Property(x => x.Kind).HasConversion<string>().HasMaxLength(20);
            e.Property(x => x.Unit).HasConversion<string>().HasMaxLength(10);
            e.Property(x => x.Title).HasMaxLength(Kubico.Domain.Pets.PetCare.MaxTitle);
            e.HasIndex(x => new { x.HouseholdId, x.NextDate });
            e.HasOne<Kubico.Domain.Pets.Pet>().WithMany().HasForeignKey(x => x.PetId).OnDelete(DeleteBehavior.Cascade);
        });

        modelBuilder.Entity<Kubico.Domain.Pets.PetRecord>(e =>
        {
            e.Property(x => x.Kind).HasConversion<string>().HasMaxLength(20);
            e.Property(x => x.Title).HasMaxLength(Kubico.Domain.Pets.PetCare.MaxTitle);
            e.Property(x => x.Notes).HasMaxLength(Kubico.Domain.Pets.PetRecord.MaxNotes);
            e.HasIndex(x => x.HouseholdId);
            e.HasOne<Kubico.Domain.Pets.Pet>().WithMany().HasForeignKey(x => x.PetId).OnDelete(DeleteBehavior.Cascade);
        });

        modelBuilder.Entity<Kubico.Domain.Pets.PetMeal>(e =>
        {
            e.HasKey(x => new { x.PetId, x.Date, x.Number });
            e.HasIndex(x => new { x.HouseholdId, x.Date });
            e.HasOne<Kubico.Domain.Pets.Pet>().WithMany().HasForeignKey(x => x.PetId).OnDelete(DeleteBehavior.Cascade);
        });

        modelBuilder.Entity<Kubico.Domain.Meals.PantryItem>(e =>
        {
            e.Property(x => x.Name).HasMaxLength(200);
            e.Property(x => x.Quantity).HasMaxLength(50);
            e.Property(x => x.Category).HasMaxLength(50);
            e.Property(x => x.Place).HasConversion<string>().HasMaxLength(20);
            e.HasIndex(x => new { x.HouseholdId, x.ExpiresOn });
            e.HasOne<Household>().WithMany().HasForeignKey(x => x.HouseholdId).OnDelete(DeleteBehavior.Cascade);
            e.HasOne<User>().WithMany().HasForeignKey(x => x.AddedByUserId).OnDelete(DeleteBehavior.SetNull);
        });

        modelBuilder.Entity<Kubico.Domain.Meters.Meter>(e =>
        {
            e.Property(x => x.Name).HasMaxLength(Kubico.Domain.Meters.Meter.MaxName);
            e.Property(x => x.Kind).HasConversion<string>().HasMaxLength(20);
            e.Property(x => x.Reference).HasMaxLength(60);
            e.Property(x => x.Phone).HasMaxLength(40);
            e.Property(x => x.Notes).HasMaxLength(500);
            e.HasIndex(x => x.HouseholdId);
            e.HasOne<Household>().WithMany().HasForeignKey(x => x.HouseholdId).OnDelete(DeleteBehavior.Cascade);
            e.HasOne<User>().WithMany().HasForeignKey(x => x.CreatedByUserId).OnDelete(DeleteBehavior.SetNull);
        });

        modelBuilder.Entity<Kubico.Domain.Meters.MeterReading>(e =>
        {
            e.Ignore(x => x.Values);
            e.HasIndex(x => new { x.MeterId, x.Date }).IsUnique();
            e.HasIndex(x => x.HouseholdId);
            e.HasOne<Kubico.Domain.Meters.Meter>().WithMany().HasForeignKey(x => x.MeterId).OnDelete(DeleteBehavior.Cascade);
            e.HasOne<User>().WithMany().HasForeignKey(x => x.CreatedByUserId).OnDelete(DeleteBehavior.SetNull);
        });

        modelBuilder.Entity<Kubico.Domain.School.SchoolCard>(e =>
        {
            e.HasKey(x => new { x.HouseholdId, x.UserId });
            e.Property(x => x.School).HasMaxLength(100);
            e.Property(x => x.ClassName).HasMaxLength(40);
            e.Property(x => x.Teacher).HasMaxLength(100);
            e.Property(x => x.TeacherContact).HasMaxLength(200);
            e.Property(x => x.SchoolPhone).HasMaxLength(40);
            e.Property(x => x.Notes).HasMaxLength(1000);
            e.HasOne<Household>().WithMany().HasForeignKey(x => x.HouseholdId).OnDelete(DeleteBehavior.Cascade);
            e.HasOne<User>().WithMany().HasForeignKey(x => x.UserId).OnDelete(DeleteBehavior.Cascade);
        });

        modelBuilder.Entity<Kubico.Domain.School.SchoolLesson>(e =>
        {
            e.HasKey(x => new { x.HouseholdId, x.UserId, x.Day, x.StartTime });
            e.Property(x => x.Subject).HasMaxLength(Kubico.Domain.School.SchoolLesson.MaxSubject);
            e.Property(x => x.Room).HasMaxLength(Kubico.Domain.School.SchoolLesson.MaxRoom);
            e.HasOne<Household>().WithMany().HasForeignKey(x => x.HouseholdId).OnDelete(DeleteBehavior.Cascade);
            e.HasOne<User>().WithMany().HasForeignKey(x => x.UserId).OnDelete(DeleteBehavior.Cascade);
        });

        modelBuilder.Entity<Kubico.Domain.School.SchoolWork>(e =>
        {
            e.Property(x => x.Kind).HasConversion<string>().HasMaxLength(20);
            e.Property(x => x.Subject).HasMaxLength(Kubico.Domain.School.SchoolLesson.MaxSubject);
            e.Property(x => x.Title).HasMaxLength(Kubico.Domain.School.SchoolWork.MaxTitle);
            e.Property(x => x.Notes).HasMaxLength(Kubico.Domain.School.SchoolWork.MaxNotes);
            e.Property(x => x.Result).HasMaxLength(Kubico.Domain.School.SchoolWork.MaxResult);
            e.Ignore(x => x.Label);
            e.HasIndex(x => new { x.HouseholdId, x.UserId, x.DueDate });
            e.HasIndex(x => x.DueDate);
            e.HasOne<Household>().WithMany().HasForeignKey(x => x.HouseholdId).OnDelete(DeleteBehavior.Cascade);
            e.HasOne<User>().WithMany().HasForeignKey(x => x.UserId).OnDelete(DeleteBehavior.Cascade);
        });

        modelBuilder.Entity<CheckIn>(e =>
        {
            e.Property(x => x.Place).HasConversion<string>().HasMaxLength(20);
            e.Property(x => x.Label).HasMaxLength(CheckIn.MaxLabel);
            e.HasIndex(x => new { x.HouseholdId, x.CreatedAt });
            e.HasIndex(x => x.UserId);
            e.HasOne<Household>().WithMany().HasForeignKey(x => x.HouseholdId).OnDelete(DeleteBehavior.Cascade);
            e.HasOne<User>().WithMany().HasForeignKey(x => x.UserId).OnDelete(DeleteBehavior.Cascade);
        });

        modelBuilder.Entity<Kubico.Domain.Wall.WallPost>(e =>
        {
            e.Property(x => x.Text).HasMaxLength(Kubico.Domain.Wall.WallPost.MaxText);
            e.HasIndex(x => new { x.HouseholdId, x.CreatedAt });
            e.HasIndex(x => new { x.HouseholdId, x.MemoryDate });
            e.HasIndex(x => x.AuthorUserId);
            e.HasOne<Household>().WithMany().HasForeignKey(x => x.HouseholdId).OnDelete(DeleteBehavior.Cascade);
            e.HasOne<User>().WithMany().HasForeignKey(x => x.AuthorUserId).OnDelete(DeleteBehavior.Cascade);
            e.HasMany(x => x.Reactions).WithOne().HasForeignKey(r => r.PostId).OnDelete(DeleteBehavior.Cascade);
        });

        modelBuilder.Entity<Kubico.Domain.Wall.WallPhoto>(e =>
        {
            e.HasKey(x => x.PostId);
            e.Property(x => x.ContentType).HasMaxLength(20);
            e.HasOne<Kubico.Domain.Wall.WallPost>().WithOne().HasForeignKey<Kubico.Domain.Wall.WallPhoto>(x => x.PostId)
                .OnDelete(DeleteBehavior.Cascade);
        });

        modelBuilder.Entity<Kubico.Domain.Wall.WallReaction>(e =>
        {
            e.HasKey(x => new { x.PostId, x.UserId });
            e.Property(x => x.Emoji).HasMaxLength(16);
            e.HasIndex(x => x.UserId);
            e.HasOne<User>().WithMany().HasForeignKey(x => x.UserId).OnDelete(DeleteBehavior.Cascade);
        });

        modelBuilder.Entity<Kubico.Domain.Polls.Poll>(e =>
        {
            e.Property(x => x.Question).HasMaxLength(Kubico.Domain.Polls.Poll.MaxQuestion);
            e.HasIndex(x => new { x.HouseholdId, x.CreatedAt });
            // O fecho automático procura só as que têm prazo e ainda não fecharam.
            e.HasIndex(x => new { x.ClosedAt, x.ClosesAt });
            e.HasIndex(x => x.CreatedByUserId);
            e.HasOne<Household>().WithMany().HasForeignKey(x => x.HouseholdId).OnDelete(DeleteBehavior.Cascade);
            e.HasOne<User>().WithMany().HasForeignKey(x => x.CreatedByUserId).OnDelete(DeleteBehavior.Cascade);
            e.HasMany(x => x.Votes).WithOne().HasForeignKey(v => v.PollId).OnDelete(DeleteBehavior.Cascade);
        });

        modelBuilder.Entity<Kubico.Domain.Polls.PollVote>(e =>
        {
            e.HasKey(x => new { x.PollId, x.UserId });
            e.HasIndex(x => x.UserId);
            e.HasOne<User>().WithMany().HasForeignKey(x => x.UserId).OnDelete(DeleteBehavior.Cascade);
        });

        modelBuilder.Entity<Kubico.Domain.Care.CareStay>(e =>
        {
            e.Property(x => x.CaregiverName).HasMaxLength(100);
            e.HasIndex(x => new { x.HouseholdId, x.EndsAt });
            e.HasIndex(x => x.CaregiverUserId);
            e.HasOne<Household>().WithMany().HasForeignKey(x => x.HouseholdId).OnDelete(DeleteBehavior.Cascade);
            e.HasOne<User>().WithMany().HasForeignKey(x => x.CaregiverUserId).OnDelete(DeleteBehavior.SetNull);
        });

        modelBuilder.Entity<Kubico.Domain.Care.CareInfo>(e =>
        {
            e.HasKey(x => x.HouseholdId);
            e.HasOne<Household>().WithOne().HasForeignKey<Kubico.Domain.Care.CareInfo>(x => x.HouseholdId).OnDelete(DeleteBehavior.Cascade);
        });

        modelBuilder.Entity<OutsideCalendar>(e =>
        {
            e.Property(x => x.Name).HasMaxLength(OutsideCalendar.MaxName);
            e.Property(x => x.Visibility).HasConversion<string>().HasMaxLength(20);
            e.HasIndex(x => x.HouseholdId);
            e.HasIndex(x => x.NextCheckAt);
            e.HasIndex(x => x.OwnerUserId);
            e.HasIndex(x => x.MemberUserId);
            e.HasOne<Household>().WithMany().HasForeignKey(x => x.HouseholdId).OnDelete(DeleteBehavior.Cascade);
            e.HasOne<User>().WithMany().HasForeignKey(x => x.OwnerUserId).OnDelete(DeleteBehavior.Cascade);
            e.HasOne<User>().WithMany().HasForeignKey(x => x.MemberUserId).OnDelete(DeleteBehavior.Cascade);
            // Um que não é da casa tem sempre dono, e um da casa nunca.
            e.ToTable(t => t.HasCheckConstraint("CK_OutsideCalendars_Owner", "(\"Visibility\" = 'Household') = (\"OwnerUserId\" IS NULL)"));
        });

        modelBuilder.Entity<OutsideEvent>(e =>
        {
            e.Property(x => x.Title).HasMaxLength(200);
            e.Property(x => x.Location).HasMaxLength(200);
            e.HasIndex(x => new { x.CalendarId, x.StartsAt });
            e.HasIndex(x => new { x.CalendarId, x.StartDate });
            e.HasOne<OutsideCalendar>().WithMany().HasForeignKey(x => x.CalendarId).OnDelete(DeleteBehavior.Cascade);
        });

        modelBuilder.Entity<Kubico.Domain.Planning.Responsibility>(e =>
        {
            e.Property(x => x.Topic).HasConversion<string>().HasMaxLength(20);
            e.Property(x => x.Title).HasMaxLength(Kubico.Domain.Planning.Responsibility.MaxTitle);
            // Cada assunto fixo tem uma só linha por casa.
            e.HasIndex(x => new { x.HouseholdId, x.Topic }).IsUnique().HasFilter("\"Topic\" <> 'Other'");
            e.HasIndex(x => x.UserId);
            e.HasOne<Household>().WithMany().HasForeignKey(x => x.HouseholdId).OnDelete(DeleteBehavior.Cascade);
            e.HasOne<User>().WithMany().HasForeignKey(x => x.UserId).OnDelete(DeleteBehavior.SetNull);
        });

        modelBuilder.Entity<Kubico.Domain.Planning.WeeklyMeeting>(e =>
        {
            e.Property(x => x.Notes).HasMaxLength(Kubico.Domain.Planning.WeeklyMeeting.MaxNotes);
            e.HasIndex(x => new { x.HouseholdId, x.WeekOf }).IsUnique();
            e.HasIndex(x => x.FinishedByUserId);
            e.HasOne<Household>().WithMany().HasForeignKey(x => x.HouseholdId).OnDelete(DeleteBehavior.Cascade);
            e.HasOne<User>().WithMany().HasForeignKey(x => x.FinishedByUserId).OnDelete(DeleteBehavior.SetNull);
        });

        modelBuilder.Entity<UserPhoto>(e =>
        {
            e.HasKey(p => p.UserId);
            e.Property(p => p.ContentType).HasMaxLength(20);
            e.HasOne<User>().WithOne().HasForeignKey<UserPhoto>(p => p.UserId).OnDelete(DeleteBehavior.Cascade);
        });

        modelBuilder.Entity<SentReminder>(e =>
        {
            e.Property(r => r.Kind).HasConversion<string>().HasMaxLength(30);
            e.HasIndex(r => new { r.UserId, r.Kind, r.EntityId, r.DueAt }).IsUnique();
            e.HasIndex(r => r.SentAt);
            e.HasOne<User>().WithMany().HasForeignKey(r => r.UserId).OnDelete(DeleteBehavior.Cascade);
        });

        modelBuilder.Entity<NotificationPreferences>(e =>
        {
            e.HasKey(p => p.UserId);
            e.Property(p => p.Delivery).HasConversion<string>().HasMaxLength(20);
            e.Property(p => p.TimeZoneId).HasMaxLength(64);
            e.HasOne<User>().WithMany().HasForeignKey(p => p.UserId).OnDelete(DeleteBehavior.Cascade);
        });

        modelBuilder.Entity<PushDevice>(e =>
        {
            e.Property(d => d.Token).HasMaxLength(512);
            e.Property(d => d.Platform).HasMaxLength(20);
            e.HasIndex(d => d.Token).IsUnique();
            e.HasIndex(d => d.UserId);
            e.HasIndex(d => d.SessionId);
            e.HasOne<User>().WithMany().HasForeignKey(d => d.UserId).OnDelete(DeleteBehavior.Cascade);
        });

        modelBuilder.Entity<Feedback>(e =>
        {
            e.Property(f => f.Kind).HasConversion<string>().HasMaxLength(20);
            e.Property(f => f.Message).HasMaxLength(2000);
            e.Property(f => f.Device).HasMaxLength(20);
            e.HasIndex(f => f.CreatedAt);
            e.HasIndex(f => new { f.UserId, f.CreatedAt });
            e.HasOne<User>().WithMany().HasForeignKey(f => f.UserId).OnDelete(DeleteBehavior.Cascade);
            e.HasOne<Household>().WithMany().HasForeignKey(f => f.HouseholdId).OnDelete(DeleteBehavior.SetNull);
        });

        modelBuilder.Entity<HouseholdPermission>(e =>
        {
            e.HasKey(p => new { p.HouseholdId, p.Role, p.Module });
            e.Property(p => p.Role).HasConversion<string>().HasMaxLength(20);
            e.Property(p => p.Module).HasConversion<string>().HasMaxLength(20);
            e.Property(p => p.Access).HasConversion<string>().HasMaxLength(20);
            e.HasOne<Household>().WithMany().HasForeignKey(p => p.HouseholdId).OnDelete(DeleteBehavior.Cascade);
        });

        modelBuilder.Entity<MemberAbsence>(e =>
        {
            e.Property(a => a.Reason).HasMaxLength(200);
            e.HasIndex(a => new { a.HouseholdId, a.EndDate });
            e.HasOne<Household>().WithMany().HasForeignKey(a => a.HouseholdId).OnDelete(DeleteBehavior.Cascade);
            e.HasOne<User>().WithMany().HasForeignKey(a => a.UserId).OnDelete(DeleteBehavior.Cascade);
        });

        modelBuilder.Entity<CalendarConnection>(e =>
        {
            e.Property(c => c.Provider).HasConversion<string>().HasMaxLength(20);
            e.Property(c => c.Status).HasConversion<string>().HasMaxLength(20);
            e.Property(c => c.ImportVisibility).HasConversion<string>().HasMaxLength(20);
            e.Property(c => c.AccountEmail).HasMaxLength(256);
            e.Property(c => c.ExternalCalendarId).HasMaxLength(512);
            e.Property(c => c.ProtectedRefreshToken).HasMaxLength(4000);
            e.Property(c => c.SyncCursor).HasMaxLength(1000);
            e.Property(c => c.LastError).HasMaxLength(1000);
            e.HasIndex(c => new { c.HouseholdId, c.UserId, c.Provider }).IsUnique();
            e.HasOne<Household>().WithMany().HasForeignKey(c => c.HouseholdId).OnDelete(DeleteBehavior.Cascade);
            e.HasOne<User>().WithMany().HasForeignKey(c => c.UserId).OnDelete(DeleteBehavior.Cascade);
        });

        modelBuilder.Entity<CalendarEventLink>(e =>
        {
            e.Property(l => l.ExternalId).HasMaxLength(512);
            e.Property(l => l.ExternalVersion).HasMaxLength(200);
            e.HasIndex(l => new { l.ConnectionId, l.EventId }).IsUnique();
            e.HasIndex(l => new { l.ConnectionId, l.ExternalId });
            e.HasOne<CalendarConnection>().WithMany().HasForeignKey(l => l.ConnectionId).OnDelete(DeleteBehavior.Cascade);
        });

        // A versão só protege se o UPDATE a levar no WHERE: vale para todas as entidades com IVersioned, sem se poder
        // esquecer nenhuma.
        foreach (var type in modelBuilder.Model.GetEntityTypes().Where(t => typeof(IVersioned).IsAssignableFrom(t.ClrType)))
        {
            type.FindProperty(nameof(IVersioned.Version))!.IsConcurrencyToken = true;
        }
    }
}
