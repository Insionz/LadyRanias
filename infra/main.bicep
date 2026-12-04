// =====================================================================================
// LadyRanias: alt som trengs for å kjøre appen i ett miljø (test eller prod).
//
// Bicep beskriver hvordan ting SKAL være. Kjører du den på nytt, sammenligner Azure med det
// som finnes, og endrer bare det som er annerledes. Prod (steg 12) er samme fil med andre parametere.
//
// Deploy:  az deployment group create -g rg-ladyranias -f infra/main.bicep -p infra/test.bicepparam
// =====================================================================================

@description('test eller prod. Brukes i navnene, så miljøene ikke blander seg.')
@allowed(['test', 'prod'])
param environmentName string

param location string = resourceGroup().location

@description('Navnet på container registryet fra steg 10 (uten hash og uten .azurecr.io).')
param acrName string

@description('Hvilken tag som deployes. CI bytter til commit-SHA med az containerapp update.')
param imageTag string = 'main'

@description('0 = slås av når ingen bruker den (billig, men treg første gang). 1 = alltid på.')
@minValue(0)
param minReplicas int = 0

@description('Object id til service principal for github-ladyranias. Får lov til å deploye nye versjoner av appen.')
param githubPrincipalId string

@description('Hovedadressen, for eksempel www.ladyranias.no. Besøk på domenet uten www sendes hit. Tom = ingen omdirigering.')
param canonicalHost string = ''

@description('Egne domener med sertifikat: [{ name, certificateId }]. Fylles inn etter at domenet er koblet til første gang (README steg 12). Uten denne ville en ny deploy fjernet domenene.')
param customDomains array = []

// ---- Innlogging (Entra External ID, steg 8). Id-er, ikke hemmeligheter. ----
param entraInstance string
param entraTenantId string
param entraClientId string

// ---- E-post (steg 9) ----
param emailSenderAddress string

@description('Hvem som får e-postvarsel om nye kontaktmeldinger. Leses fra en miljøvariabel ved deploy, så adressen ikke ligger i git.')
param emailNotifyAddress string

// ---- Hemmeligheter: @secure() gjør at de aldri vises i logger eller i portalen ----
@secure()
param entraClientSecret string

@secure()
param emailConnectionString string

// ---- Varsler (steg 13, del 3) ----
@description('Hvem som får e-post når noe er galt. Tom = ingen varsler (test). Krever canonicalHost, som tilgjengelighetstesten sjekker.')
param alertEmail string = ''

@description('Månedsbudsjett for hele ressursgruppen, i valutaen abonnementet faktureres i. Varsel ved 80 % brukt og 100 % forventet.')
param monthlyBudget int = 0

// =====================================================================================
// Felles for alle miljøer: logging og Container Apps-miljøet
// =====================================================================================

resource logAnalytics 'Microsoft.OperationalInsights/workspaces@2023-09-01' = {
  name: 'log-ladyranias'
  location: location
  properties: {
    sku: { name: 'PerGB2018' }
    retentionInDays: 30
  }
}

resource containerEnvironment 'Microsoft.App/managedEnvironments@2024-03-01' = {
  name: 'cae-ladyranias'
  location: location
  properties: {
    appLogsConfiguration: {
      destination: 'log-analytics'
      logAnalyticsConfiguration: {
        customerId: logAnalytics.properties.customerId
        sharedKey: logAnalytics.listKeys().primarySharedKey
      }
    }
  }
}

// Registryet finnes allerede (steg 10). «existing» betyr: ikke lag det, bare slå det opp.
resource registry 'Microsoft.ContainerRegistry/registries@2023-07-01' existing = {
  name: acrName
}

// =====================================================================================
// Per miljø: storage, identitet, roller og selve appen
// =====================================================================================

// Navn må være unikt i hele Azure. uniqueString lager en fast «hash» av ressursgruppen.
var storageName = take('stlr${environmentName}${uniqueString(resourceGroup().id)}', 24)

resource storage 'Microsoft.Storage/storageAccounts@2023-05-01' = {
  name: storageName
  location: location
  sku: { name: 'Standard_LRS' }
  kind: 'StorageV2'
  properties: {
    minimumTlsVersion: 'TLS1_2'
    allowBlobPublicAccess: false
    allowSharedKeyAccess: false // ingen nøkler: bare innlogging med identitet
    supportsHttpsTrafficOnly: true
  }
}

// Identiteten appen kjører som. Laget før appen, så rollene er på plass når appen starter.
resource identity 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' = {
  name: 'id-ladyranias-${environmentName}'
  location: location
}

// Innebygde roller i Azure har faste id-er.
var roles = {
  acrPull: '7f951dda-4ed3-4680-a7ca-43fe172d538d'
  storageTableDataContributor: '0a9a7e1f-b9d0-4cc4-a60d-0319b160aaa3'
  storageBlobDataContributor: 'ba92f5b4-2d11-453d-a403-e96b0029c9fe'
  storageQueueDataContributor: '974c5e8b-45b9-4653-ba55-5f855dd0fb88'
  contributor: 'b24988ac-6180-42a0-ab88-20f7382dd24c'
}

resource acrPull 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(registry.id, identity.id, roles.acrPull)
  scope: registry
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roles.acrPull)
    principalId: identity.properties.principalId
    principalType: 'ServicePrincipal'
  }
}

// Én rolle per tjeneste i storage-kontoen. «for» lager tre tildelinger fra lista.
resource storageRoles 'Microsoft.Authorization/roleAssignments@2022-04-01' = [
  for role in [roles.storageTableDataContributor, roles.storageBlobDataContributor, roles.storageQueueDataContributor]: {
    name: guid(storage.id, identity.id, role)
    scope: storage
    properties: {
      roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', role)
      principalId: identity.properties.principalId
      principalType: 'ServicePrincipal'
    }
  }
]

// Application Insights (steg 13): forespørsler, feil, kall til Storage og loggene fra appen.
// Dataene lagres i det felles Log Analytics-workspacet, så alt kan søkes i samme sted.
resource appInsights 'Microsoft.Insights/components@2020-02-02' = {
  name: 'appi-ladyranias-${environmentName}'
  location: location
  kind: 'web'
  properties: {
    Application_Type: 'web'
    WorkspaceResourceId: logAnalytics.id
  }
}

resource app 'Microsoft.App/containerApps@2024-03-01' = {
  name: 'ca-ladyranias-${environmentName}'
  location: location
  identity: {
    type: 'UserAssigned'
    userAssignedIdentities: { '${identity.id}': {} }
  }
  properties: {
    managedEnvironmentId: containerEnvironment.id
    configuration: {
      activeRevisionsMode: 'Single'
      ingress: {
        external: true
        targetPort: 8080
        allowInsecure: false // http omdirigeres til https av Azure
        customDomains: [
          for domain in customDomains: {
            name: domain.name
            certificateId: domain.certificateId
            bindingType: 'SniEnabled'
          }
        ]
      }
      registries: [
        {
          server: registry.properties.loginServer
          identity: identity.id // henter imaget med identiteten, uten passord
        }
      ]
      secrets: [
        { name: 'entra-client-secret', value: entraClientSecret }
        { name: 'email-connection-string', value: emailConnectionString }
        { name: 'appinsights-connection-string', value: appInsights.properties.ConnectionString }
      ]
    }
    template: {
      containers: [
        {
          name: 'ladyranias'
          image: '${registry.properties.loginServer}/ladyranias:${imageTag}'
          // Den minste størrelsen. Siden har lite trafikk, og det er bare bildeopplasting som trenger litt minne.
          // Container Apps tar betalt per sekund for det som er satt av, så dette halverer prisen fra 0,5 vCPU og 1 GiB.
          resources: { cpu: json('0.25'), memory: '0.5Gi' }
          // __ i navnet betyr : i konfigurasjonen. secretRef henter verdien fra secrets over.
          env: [
            { name: 'ASPNETCORE_ENVIRONMENT', value: 'Production' }
            { name: 'AZURE_CLIENT_ID', value: identity.properties.clientId }
            { name: 'Storage__AccountName', value: storage.name }
            { name: 'ForwardedHeaders__TrustAllProxies', value: 'true' }
            { name: 'CanonicalHost', value: canonicalHost }
            { name: 'AzureAd__Instance', value: entraInstance }
            { name: 'AzureAd__TenantId', value: entraTenantId }
            { name: 'AzureAd__ClientId', value: entraClientId }
            { name: 'AzureAd__ClientSecret', secretRef: 'entra-client-secret' }
            { name: 'Email__ConnectionString', secretRef: 'email-connection-string' }
            { name: 'Email__SenderAddress', value: emailSenderAddress }
            { name: 'Email__NotifyAddress', value: emailNotifyAddress }
            // Finnes denne, sender appen telemetri til Application Insights (se TelemetryComponent).
            { name: 'APPLICATIONINSIGHTS_CONNECTION_STRING', secretRef: 'appinsights-connection-string' }
            // Navnet appen får i Application Insights (cloud_RoleName).
            { name: 'OTEL_SERVICE_NAME', value: 'ladyranias-${environmentName}' }
          ]
          // Azure spør appen jevnlig om den har det bra (steg 13). Hvert minutt holder: hver sjekk gjør appen «aktiv»
          // i Azure, og aktiv tid koster åtte ganger så mye vCPU som tid i ro.
          // Startup:   venter til appen har startet før de andre slår inn (opptil 10 × 3 s = 30 s).
          // Liveness:  svarer ikke /health/live 3 ganger på rad, startes containeren på nytt.
          // Readiness: svarer ikke /health/ready (Table Storage), får containeren ikke trafikk før den svarer igjen.
          // Samme rekkefølge som Azure lagrer dem i. Ellers viser what-if dem som endret hver gang.
          probes: [
            {
              type: 'Liveness'
              httpGet: { path: '/health/live', port: 8080 }
              periodSeconds: 60
              failureThreshold: 3
            }
            {
              type: 'Readiness'
              httpGet: { path: '/health/ready', port: 8080 }
              periodSeconds: 60
              timeoutSeconds: 5
              failureThreshold: 3
            }
            {
              type: 'Startup'
              httpGet: { path: '/health/live', port: 8080 }
              periodSeconds: 3
              failureThreshold: 10
            }
          ]
        }
      ]
      scale: {
        minReplicas: minReplicas
        maxReplicas: 1 // grensen i kontaktskjemaet og bakgrunnsjobben ligger i minnet til én instans
      }
    }
  }
  dependsOn: [acrPull] // appen kan ikke hente imaget før rollen finnes
}

// GitHub får lov til å deploye nye versjoner av akkurat denne appen, og ikke noe annet.
resource githubDeploy 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(app.id, githubPrincipalId, roles.contributor)
  scope: app
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roles.contributor)
    principalId: githubPrincipalId
    principalType: 'ServicePrincipal'
  }
}

// =====================================================================================
// Varsler (steg 13, del 3). Bare der alertEmail er satt, altså i prod.
// Test sover når ingen bruker den, og en tilgjengelighetstest ville holdt den våken.
// =====================================================================================

var alertsEnabled = !empty(alertEmail)

// Hvem som varsles, og hvordan. Alle varslene under peker hit.
resource actionGroup 'Microsoft.Insights/actionGroups@2023-01-01' = if (alertsEnabled) {
  name: 'ag-ladyranias-${environmentName}'
  location: 'global'
  properties: {
    groupShortName: 'ladyranias' // høyst 12 tegn, står i SMS og e-post
    enabled: true
    emailReceivers: [
      { name: 'utvikler', emailAddress: alertEmail, useCommonAlertSchema: true }
    ]
  }
}

// 1) Er siden oppe? Azure spør /health/ready utenfra hvert 15. minutt fra to steder i Europa.
//    Sjekker også at sertifikatet er gyldig i minst 7 dager til (de fornyes av seg selv, men hvis ikke ...).
resource availabilityTest 'Microsoft.Insights/webtests@2022-06-15' = if (alertsEnabled) {
  name: 'avail-ladyranias-${environmentName}'
  location: location
  // Kobler testen til App Insights-ressursen, så den vises under «Availability» der.
  tags: { 'hidden-link:${appInsights.id}': 'Resource' }
  kind: 'standard'
  properties: {
    SyntheticMonitorId: 'avail-ladyranias-${environmentName}'
    Name: 'Forsiden svarer (${canonicalHost})'
    Enabled: true
    Kind: 'standard'
    Frequency: 900
    Timeout: 30
    RetryEnabled: true // ett nytt forsøk før det regnes som feil, så et enkelt nettverkshikke ikke gir varsel
    Locations: [
      { Id: 'emea-nl-ams-azr' } // West Europe
      { Id: 'emea-gb-db3-azr' } // North Europe
    ]
    Request: {
      RequestUrl: 'https://${canonicalHost}/health/ready'
      HttpVerb: 'GET'
      ParseDependentRequests: false
    }
    ValidationRules: {
      ExpectedHttpStatusCode: 200
      SSLCheck: true
      SSLCertRemainingLifetimeCheck: 7
    }
  }
}

// Varsel når begge stedene feiler. Ett sted alene kan være et nettverksproblem hos Microsoft.
resource availabilityAlert 'Microsoft.Insights/metricAlerts@2018-03-01' = if (alertsEnabled) {
  name: 'alert-ladyranias-${environmentName}-nede'
  location: 'global'
  properties: {
    description: 'www.ladyranias.no svarer ikke'
    severity: 1
    enabled: true
    scopes: [availabilityTest.id, appInsights.id]
    evaluationFrequency: 'PT5M'
    windowSize: 'PT15M'
    criteria: {
      'odata.type': 'Microsoft.Azure.Monitor.WebtestLocationAvailabilityCriteria'
      webTestId: availabilityTest.id
      componentId: appInsights.id
      failedLocationCount: 2
    }
    actions: [{ actionGroupId: actionGroup.id }]
  }
}

// 2) Serverfeil: minst én 500-feil siste 15 minutter.
resource serverErrorAlert 'Microsoft.Insights/scheduledQueryRules@2023-12-01' = if (alertsEnabled) {
  name: 'alert-ladyranias-${environmentName}-5xx'
  location: location
  properties: {
    displayName: 'LadyRanias: serverfeil (5xx)'
    description: 'Appen har svart med 500-feil. Se Failures i App Insights.'
    severity: 2
    enabled: true
    scopes: [appInsights.id]
    evaluationFrequency: 'PT15M'
    windowSize: 'PT15M'
    criteria: {
      allOf: [
        {
          query: 'requests | where toint(resultCode) >= 500'
          timeAggregation: 'Count'
          operator: 'GreaterThan'
          threshold: 0
          failingPeriods: { numberOfEvaluationPeriods: 1, minFailingPeriodsToAlert: 1 }
        }
      ]
    }
    autoMitigate: true // varselet lukkes av seg selv når feilene slutter
    actions: { actionGroups: [actionGroup.id] }
  }
}

// 3) Et kontaktvarsel har feilet så mange ganger at det er lagt i poison-køen.
//    Da har mamma ikke fått e-post om en melding. Teksten kommer fra ContactNotificationWorker.
resource poisonAlert 'Microsoft.Insights/scheduledQueryRules@2023-12-01' = if (alertsEnabled) {
  name: 'alert-ladyranias-${environmentName}-poison'
  location: location
  properties: {
    displayName: 'LadyRanias: kontaktvarsel i poison-køen'
    description: 'En kontaktmelding ble ikke varslet på e-post. Meldingen ligger i admin, men se på feilen i App Insights.'
    severity: 2
    enabled: true
    scopes: [appInsights.id]
    evaluationFrequency: 'PT15M'
    windowSize: 'PT15M'
    criteria: {
      allOf: [
        {
          query: 'traces | where severityLevel >= 3 and message has "poison"'
          timeAggregation: 'Count'
          operator: 'GreaterThan'
          threshold: 0
          failingPeriods: { numberOfEvaluationPeriods: 1, minFailingPeriodsToAlert: 1 }
        }
      ]
    }
    autoMitigate: false // hver melding er en egen sak, ikke noe som «går over»
    actions: { actionGroups: [actionGroup.id] }
  }
}

// 4) Budsjett for hele ressursgruppen (test og prod sammen).
resource budget 'Microsoft.Consumption/budgets@2023-11-01' = if (alertsEnabled && monthlyBudget > 0) {
  name: 'budget-ladyranias'
  properties: {
    category: 'Cost'
    amount: monthlyBudget
    timeGrain: 'Monthly'
    timePeriod: { startDate: '2026-11-01' } // må være den 1. i en måned, og skal ikke endres etterpå
    notifications: {
      brukt80: {
        enabled: true
        operator: 'GreaterThan'
        threshold: 80
        thresholdType: 'Actual'
        contactEmails: [alertEmail]
      }
      forventet100: {
        enabled: true
        operator: 'GreaterThan'
        threshold: 100
        thresholdType: 'Forecasted'
        contactEmails: [alertEmail]
      }
    }
  }
}

output url string = 'https://${app.properties.configuration.ingress.fqdn}'
output containerAppName string = app.name
output storageAccountName string = storage.name
